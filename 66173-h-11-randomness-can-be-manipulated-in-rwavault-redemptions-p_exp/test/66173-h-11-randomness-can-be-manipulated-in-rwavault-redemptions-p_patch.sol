// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RWAVault.redeemNFT() records
// redepositUnlockAt[id] = now + REDEPOSIT_COOLDOWN and depositAsset() rejects an id before
// that time, the cooldown on re-deposits recommended by Pashov Audit Group (H-11).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/66173-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p.sol";

// Patch verification for finding 66173 (RWAVault redemption randomness can be re-rolled).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66173-h-11-randomness-can-be-manipulated-in-rwavault-redemptions-p_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66173PatchTest is Test {
    /// Same attack, patched vault: Bob's redeposit of the NFT he just redeemed reverts,
    /// so he cannot roll the next VRF word and the whole run() is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RWA rwa = e.rwa();
        RWAVault vault = e.vault();

        vm.expectRevert(bytes("redeposit cooldown"));
        e.run();

        // Nothing of the attack sticks: Bob never got NFT 2 and never re-rolled.
        assertTrue(rwa.ownerOf(2) != address(e), "bob does not own 2");
        assertEq(e.spins(), 0, "no re-roll");
        assertEq(e.firstId(), 0, "no rejected draw recorded");
        assertEq(vault.redepositUnlockAt(1), 0, "cooldown write rolled back with the attack");
    }

    /// The same steps one by one, outside the atomic run(): Bob redeems the draw he does not
    /// want, the redeposit reverts, and Alice's NFT 2 stays in the vault.
    function test_patched_aliceNftStaysInVault() public {
        Exploit e = new Exploit();
        RWA rwa = e.rwa();
        VrfConsumer vrf = e.vrf();
        RWAVault vault = e.vault();
        Alice alice = e.alice();
        address bob = address(this);

        rwa.mint(bob, 1);
        rwa.mint(address(alice), 2);
        rwa.approve(address(vault), 1);
        vault.depositAsset(1);
        alice.deposit(rwa, vault, 2);

        (, uint256 next) = vault.getNextRandomNFT();
        assertEq(next, 1, "first draw is NFT 1");
        uint256 got = vault.redeemNFT();
        assertEq(got, 1, "bob redeemed NFT 1");
        assertEq(vault.redepositUnlockAt(1), block.timestamp + vault.REDEPOSIT_COOLDOWN(), "cooldown started");

        rwa.approve(address(vault), 1);
        vm.expectRevert(bytes("redeposit cooldown"));
        vault.depositAsset(1);

        vrf.fulfillRandomWords();
        (, next) = vault.getNextRandomNFT();
        assertEq(next, 2, "only NFT 2 is left to draw");
        assertEq(rwa.ownerOf(2), address(vault), "Alice's NFT 2 is still in the vault");
        assertEq(rwa.ownerOf(1), bob, "bob keeps the draw he got");
    }

    /// Honest use still works: deposits of fresh ids are unaffected, redemption works, and a
    /// redeemed NFT can be deposited again once the cooldown has passed.
    function test_patched_depositRedeemAndRedepositAfterCooldown() public {
        Exploit e = new Exploit();
        RWA rwa = e.rwa();
        RWAVault vault = e.vault();
        address user = address(this);

        rwa.mint(user, 7);
        rwa.mint(user, 8);
        rwa.approve(address(vault), 7);
        vault.depositAsset(7);
        rwa.approve(address(vault), 8);
        vault.depositAsset(8);
        assertEq(rwa.ownerOf(7), address(vault), "7 deposited");
        assertEq(rwa.ownerOf(8), address(vault), "8 deposited");

        // word is 0 -> index 0 -> NFT 7
        uint256 got = vault.redeemNFT();
        assertEq(got, 7, "redeemed the drawn id");
        assertEq(rwa.ownerOf(7), user, "user received it");

        uint256 unlock = vault.redepositUnlockAt(7);
        assertEq(unlock, block.timestamp + 1 days, "unlock time");

        rwa.approve(address(vault), 7);
        vm.warp(unlock - 1);
        vm.expectRevert(bytes("redeposit cooldown"));
        vault.depositAsset(7);

        vm.warp(unlock);
        vault.depositAsset(7);
        assertEq(rwa.ownerOf(7), address(vault), "redeposit allowed after the cooldown");
        (, uint256 next) = vault.getNextRandomNFT();
        assertEq(next, 8, "array is [8, 7] after the swap-and-pop and the redeposit");
    }
}
