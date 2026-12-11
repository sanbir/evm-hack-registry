// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RWAVault.redeemNFT records
// when each id may be deposited again, and RWAVault.depositAsset rejects that id until
// the cooldown has passed, as the Pashov audit recommends. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/66352-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p.sol";

// Patch verification for finding 66352 (RWAVault redemptions can be re-rolled by depositing
// the unwanted NFT again). The control (the attack succeeds on the original code) is the
// PoC's own test, test/66352-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66352PatchTest is Test {
    /// Same attack, patched vault: Bob redeems the random NFT 1 and tries to put it
    /// straight back, the deposit reverts with "cooldown" and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RWA rwa = e.rwa();

        vm.expectRevert(bytes("cooldown"));
        e.run();

        // The run was rolled back: neither NFT exists outside the revert, so Bob holds no
        // NFT 2, no re-roll was counted and no new VRF word was consumed.
        assertEq(rwa.ownerOf(2), address(0), "NFT 2 not taken");
        assertEq(rwa.ownerOf(1), address(0), "NFT 1 not taken");
        assertEq(e.spins(), 0, "no re-roll");
        assertEq(e.firstId(), 0, "no rejected draw recorded");
        assertEq(e.vrf().cursor(), 0, "no new word consumed");
    }

    /// The re-roll step itself, run in isolation: after Bob redeems the random NFT 1,
    /// depositing it again reverts and Alice's NFT 2 stays in the vault.
    function test_patched_redepositAfterRedeemReverts() public {
        (RWA rwa,, RWAVault vault, Alice alice) = _deploy();
        address bob = address(0xB0B);
        rwa.mint(bob, 1);
        rwa.mint(address(alice), 2);
        vm.startPrank(bob);
        rwa.approve(address(vault), 1);
        vault.depositAsset(1);
        vm.stopPrank();
        alice.deposit(rwa, vault, 2);

        (, uint256 next) = vault.getNextRandomNFT();
        assertEq(next, 1, "word 0 selects NFT 1");
        vm.startPrank(bob);
        assertEq(vault.redeemNFT(), 1, "Bob draws NFT 1");
        rwa.approve(address(vault), 1);
        vm.expectRevert(bytes("cooldown"));
        vault.depositAsset(1);
        vm.stopPrank();

        assertEq(vault.redepositAllowedAt(1), block.timestamp + vault.REDEPOSIT_COOLDOWN(), "cooldown stored");
        assertEq(rwa.ownerOf(1), bob, "Bob keeps the NFT he drew");
        assertEq(rwa.ownerOf(2), address(vault), "Alice's NFT 2 stays in the vault");
    }

    /// Honest flows still work: deposits of fresh ids are immediate, redemption still sends
    /// the randomly drawn NFT, and a redeemed id can be deposited again once the cooldown ends.
    function test_patched_depositRedeemAndRedepositAfterCooldown() public {
        (RWA rwa, VrfConsumer vrf, RWAVault vault, Alice alice) = _deploy();
        address bob = address(0xB0B);
        rwa.mint(bob, 1);
        rwa.mint(address(alice), 2);
        rwa.mint(bob, 3);

        vm.startPrank(bob);
        rwa.approve(address(vault), 1);
        vault.depositAsset(1);
        vm.stopPrank();
        alice.deposit(rwa, vault, 2);
        assertEq(vault.ids(0), 1, "ids[0]");
        assertEq(vault.ids(1), 2, "ids[1]");

        // Redemption draws index word % length = 0 -> NFT 1.
        vm.prank(bob);
        assertEq(vault.redeemNFT(), 1, "random draw");
        assertEq(rwa.ownerOf(1), bob, "redeemed to caller");
        assertEq(vault.ids(0), 2, "array compacted");

        // A different, never-redeemed id is not affected by the cooldown.
        vm.startPrank(bob);
        rwa.approve(address(vault), 3);
        vault.depositAsset(3);
        vm.stopPrank();
        assertEq(rwa.ownerOf(3), address(vault), "fresh id deposited at once");

        // One second before the cooldown ends the redeposit still reverts; at the end it works.
        uint256 allowedAt = vault.redepositAllowedAt(1);
        vm.warp(allowedAt - 1);
        vm.startPrank(bob);
        rwa.approve(address(vault), 1);
        vm.expectRevert(bytes("cooldown"));
        vault.depositAsset(1);
        vm.warp(allowedAt);
        vault.depositAsset(1);
        vm.stopPrank();
        assertEq(rwa.ownerOf(1), address(vault), "redeposit after cooldown");

        // The next VRF word draws again from the refreshed set.
        vrf.fulfillRandomWords(); // word 1 -> index 1 of [2, 3, 1]
        (uint256 idx, uint256 id) = vault.getNextRandomNFT();
        assertEq(idx, 1, "index");
        assertEq(id, 3, "next draw");
        vm.prank(bob);
        assertEq(vault.redeemNFT(), 3, "redeem next draw");
        assertEq(rwa.ownerOf(3), bob, "drawn NFT sent");
        assertEq(rwa.ownerOf(2), address(vault), "Alice's NFT 2 untouched");
    }

    function _deploy() internal returns (RWA rwa, VrfConsumer vrf, RWAVault vault, Alice alice) {
        rwa = new RWA();
        vrf = new VrfConsumer();
        vault = new RWAVault(rwa, vrf);
        alice = new Alice();
    }
}
