// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's synthetic file (patch/fix.diff): Carousel.delistInRollover()
// no longer swap-and-pops the rollover queue; it zeroes the owner's QueueItem in place, and
// mintRollovers() skips zeroed entries. This is the fix Y2K shipped in Earthquake PR #127.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh.sol";

// Patch verification for finding 18534 (Sherlock 2023-03-Y2K #72, H-2).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh_exp.sol.
//
// Run offline: cd 18534-h-2-earlier-users-in-rollover-queue-can-grief-later-users-sh_exp && forge test --offline -vv
contract RolloverQueueGriefPatchTest is Test {
    uint256 internal constant EPOCH = 1;
    uint256 internal constant NEXT_EPOCH = 2;
    uint256 internal constant RELAYER_FEE = 1 ether;
    uint256 internal constant DEPOSIT = 10 ether;

    Carousel internal vault;
    MockERC20 internal asset;
    MockERC20 internal emissionsToken;

    address internal alice = address(0xA11CE); // earlier queue user (the griefer)
    address internal bob = address(0xB0B); // later queue user (the victim)
    address internal carol = address(0xCA201); // third queue user

    /// Same attack, patched Carousel: the Playground Exploit runs its exact sequence. Alice's
    /// delist no longer pops the queue, so the run's own check that the queue shrank to
    /// length 1 fails and the whole run (including the grief) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Carousel v = exploit.vault();
        MockERC20 a = exploit.asset();
        address victim = address(exploit.bob());

        vm.expectRevert(bytes("queue not shrunk"));
        exploit.run();

        assertEq(exploit.bobNewEpochShares(), 0, "no harm recorded");
        assertEq(v.balanceOf(victim, EPOCH), 0, "no stranded old-epoch shares");
        assertEq(v.getRolloverQueueLenght(), 0, "queue untouched");
        assertEq(a.balanceOf(victim), 0, "nothing minted to the victim either (run rolled back)");
    }

    /// The harm itself, replayed step by step on the patched Carousel: after Alice is processed
    /// and delists, the relayer's next mintRollovers still reaches Bob and rolls him over.
    function test_patched_laterUserStillRolledOver() public {
        _setUpQueue(false);
        _resolveAndOpenNext();

        vault.mintRollovers(NEXT_EPOCH, 1);
        assertEq(vault.rolloverAccounting(NEXT_EPOCH), 1, "Alice processed");
        assertEq(vault.balanceOf(alice, NEXT_EPOCH), DEPOSIT - RELAYER_FEE, "Alice rolled over");

        // The grief attempt: Alice delists after being processed.
        vm.prank(alice);
        vault.delistInRollover(alice);
        assertEq(vault.getRolloverQueueLenght(), 2, "queue is not shrunk: Alice's entry is zeroed in place");
        assertFalse(vault.isEnlistedInRolloverQueue(alice), "Alice delisted");
        assertTrue(vault.isEnlistedInRolloverQueue(bob), "Bob still enlisted");
        (uint256 bobAssets, uint256 bobEpoch) = vault.getRolloverBalance(bob);
        assertEq(bobAssets, DEPOSIT, "Bob's entry unchanged");
        assertEq(bobEpoch, EPOCH, "Bob still queued for the resolved epoch");

        uint256 relayerBefore = asset.balanceOf(address(this));
        vault.mintRollovers(NEXT_EPOCH, 100);

        // Bob is rolled over: no shares stranded, new-epoch shares minted.
        assertEq(vault.balanceOf(bob, NEXT_EPOCH), DEPOSIT - RELAYER_FEE, "Bob got his new-epoch shares");
        assertEq(vault.balanceOf(bob, EPOCH), 0, "Bob's old-epoch shares burned, nothing stranded");
        (bobAssets, bobEpoch) = vault.getRolloverBalance(bob);
        assertEq(bobEpoch, NEXT_EPOCH, "Bob's rollover now points at the new epoch");
        assertEq(bobAssets, DEPOSIT - RELAYER_FEE, "Bob's rollover amount net of the relayer fee");
        assertEq(vault.rolloverAccounting(NEXT_EPOCH), 2, "cursor advanced past Bob");
        assertEq(asset.balanceOf(address(this)) - relayerBefore, RELAYER_FEE, "relayer paid for Bob only");
    }

    /// Delisting before being processed: the zeroed entry is skipped (no shares, no relayer
    /// fee), the users after it are still processed, a second delist reverts, and the delisted
    /// user can re-enlist into the same slot.
    function test_patched_delistedEntrySkippedAndReenlistWorks() public {
        _setUpQueue(true); // queue: [Alice, Bob, Carol]
        _resolveAndOpenNext();

        vm.prank(bob);
        vault.delistInRollover(bob);
        vm.prank(bob);
        vm.expectRevert(Carousel.NoRolloverQueued.selector);
        vault.delistInRollover(bob);

        uint256 relayerBefore = asset.balanceOf(address(this));
        vault.mintRollovers(NEXT_EPOCH, 100);
        assertEq(vault.balanceOf(alice, NEXT_EPOCH), DEPOSIT - RELAYER_FEE, "Alice rolled over");
        assertEq(vault.balanceOf(bob, NEXT_EPOCH), 0, "delisted Bob not rolled over");
        assertEq(vault.balanceOf(bob, EPOCH), DEPOSIT, "Bob keeps his old-epoch shares to withdraw");
        assertEq(vault.balanceOf(carol, NEXT_EPOCH), DEPOSIT - RELAYER_FEE, "Carol (after Bob) rolled over");
        assertEq(asset.balanceOf(address(this)) - relayerBefore, 2 * RELAYER_FEE, "relayer paid for 2 mints, not 3");
        assertEq(vault.rolloverAccounting(NEXT_EPOCH), 3, "cursor at the end of the queue");

        // Bob re-enlists: same slot is reused, no duplicate entry.
        vm.prank(bob);
        vault.enlistInRollover(EPOCH, DEPOSIT, bob);
        assertEq(vault.getRolloverQueueLenght(), 3, "no duplicate entry");
        assertEq(vault.getRolloverIndex(bob), 1, "Bob back in his old slot");
        assertTrue(vault.isEnlistedInRolloverQueue(bob), "Bob enlisted again");
    }

    function _setUpQueue(bool withCarol) internal {
        vm.warp(1_675_884_389);
        asset = new MockERC20("Underlying", "UND");
        emissionsToken = new MockERC20("Emissions", "EMI");
        // This test is the factory (msg.sender), controller, treasury and the relayer.
        vault = new Carousel(
            Carousel.ConstructorArgs({
                isWETH: false,
                assetAddress: address(asset),
                name: "Carousel",
                symbol: "CAR",
                tokenURI: "uri",
                token: address(0x1234),
                strike: 1e18,
                controller: address(this),
                treasury: address(this),
                emissionsToken: address(emissionsToken),
                relayerFee: RELAYER_FEE,
                depositFee: 0
            })
        );
        vault.setEpoch(uint40(block.timestamp + 1 days), uint40(block.timestamp + 2 days), EPOCH);
        vault.setEmissions(EPOCH, 0);

        _enlist(alice);
        _enlist(bob);
        if (withCarol) _enlist(carol);
    }

    function _enlist(address user) internal {
        asset.mint(user, DEPOSIT);
        vm.startPrank(user);
        asset.approve(address(vault), type(uint256).max);
        vault.deposit(EPOCH, DEPOSIT, user);
        vault.enlistInRollover(EPOCH, DEPOSIT, user);
        vm.stopPrank();
    }

    function _resolveAndOpenNext() internal {
        vm.warp(block.timestamp + 2 days + 1);
        vault.resolveEpoch(EPOCH);
        vault.setClaimTVL(EPOCH, vault.finalTVL(EPOCH) * 2);
        vault.setEpoch(uint40(block.timestamp + 1 days), uint40(block.timestamp + 2 days), NEXT_EPOCH);
    }
}
