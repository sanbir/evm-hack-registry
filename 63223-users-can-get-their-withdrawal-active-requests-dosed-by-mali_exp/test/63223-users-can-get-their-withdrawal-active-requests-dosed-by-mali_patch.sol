// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UnstakeCooldown.transfer caps
// each receiver's request queue, the limits Strata shipped in commit da327dc. Accounts
// other than the receiver may create at most 40 of its requests; once the receiver has
// 70, further requests are merged into the last one. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/63223-users-can-get-their-withdrawal-active-requests-dosed-by-mali.sol";

// Patch verification for finding 63223 (anyone can inflate another user's cooldown queue).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63223-users-can-get-their-withdrawal-active-requests-dosed-by-mali_exp.sol.
//
// Run offline: forge test --offline -vv
contract StrataWithdrawDoSPatchTest is Test {
    address constant VICTIM = address(0xA11CE);

    /// Same attack, patched cooldown: the 40th spam request for the victim reverts, so
    /// run() never reaches the finalize measurement and the victim's queue never grows
    /// past the public cap.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        UnstakeCooldown cooldown = exploit.cooldown();
        MockERC20 token = exploit.token();

        vm.expectRevert(bytes("ExternalReceiverRequestLimitReached"));
        exploit.run();

        // The whole attack transaction is rolled back: no requests, no tokens moved.
        assertEq(cooldown.requestCount(VICTIM), 0, "no requests booked");
        assertEq(exploit.victimRequests(), 0, "run() never got past the spam loop");
        assertEq(exploit.extrapolatedGas(), 0, "no DoS measurement");
        assertEq(token.balanceOf(address(cooldown)), 0, "nothing pulled");

        // Replay the attack step by step from outside to show where it stops: the
        // victim's queue tops out at PUBLIC_REQUEST_SLOTS_CAP = 40 (1 legit + 39 spam).
        token.mint(address(this), 1000 ether + 80);
        token.approve(address(cooldown), type(uint256).max);
        cooldown.transfer(address(token), VICTIM, 1000 ether);
        uint256 spamAccepted;
        for (uint256 i = 0; i < 80; i++) {
            try cooldown.transfer(address(token), VICTIM, 1) {
                spamAccepted++;
            } catch Error(string memory reason) {
                assertEq(reason, "ExternalReceiverRequestLimitReached", "cap reason");
            }
        }
        assertEq(spamAccepted, 39, "only 39 spam requests fit under the cap");
        assertEq(cooldown.requestCount(VICTIM), 40, "queue capped at 40");

        // The victim can still finalize: bounded loop, full amount paid out.
        vm.warp(block.timestamp + 7 days);
        uint256 g0 = gasleft();
        cooldown.finalize(VICTIM);
        uint256 used = g0 - gasleft();
        emit log_named_uint("finalize gas with a capped queue", used);
        assertLt(used, 30_000_000, "finalize fits in a block");
        assertEq(token.balanceOf(VICTIM), 1000 ether + 39, "victim receives the unstake");
        assertEq(cooldown.requestCount(VICTIM), 0, "queue cleared");
    }

    /// Honest flows still work: a receiver can create its own requests beyond the
    /// public cap, the 71st+ requests are merged into the last slot, and finalize pays
    /// out every token.
    function test_patched_selfRequestsMergeAtHardLimitAndFinalize() public {
        MockERC20 token = new MockERC20("USDe", "USDe");
        UnstakeCooldown cooldown = new UnstakeCooldown(token);
        address alice = address(0xA11CE);
        address strategy = address(0x5747);

        // A third party (e.g. a strategy paying out) can still create requests for alice.
        token.mint(strategy, 10 ether);
        vm.startPrank(strategy);
        token.approve(address(cooldown), type(uint256).max);
        cooldown.transfer(address(token), alice, 10 ether);
        vm.stopPrank();
        assertEq(cooldown.requestCount(alice), 1, "third-party request accepted");

        // Alice herself goes past both the public cap (40) and the hard limit (70).
        token.mint(alice, 100 ether);
        vm.startPrank(alice);
        token.approve(address(cooldown), type(uint256).max);
        for (uint256 i = 0; i < 100; i++) {
            cooldown.transfer(address(token), alice, 1 ether);
        }
        vm.stopPrank();
        assertEq(cooldown.requestCount(alice), 70, "queue held at MAX_ACTIVE_REQUEST_SLOTS");
        (, , uint256 lastAmount) = cooldown.requestsOf(alice, 69);
        assertEq(lastAmount, 32 ether, "the 70th request plus the 31 merged into it");

        vm.warp(block.timestamp + 7 days);
        cooldown.finalize(alice);
        assertEq(token.balanceOf(alice), 110 ether, "alice gets everything back");
        assertEq(token.balanceOf(address(cooldown)), 0, "cooldown emptied");
        assertEq(cooldown.requestCount(alice), 0, "queue cleared");
    }
}
