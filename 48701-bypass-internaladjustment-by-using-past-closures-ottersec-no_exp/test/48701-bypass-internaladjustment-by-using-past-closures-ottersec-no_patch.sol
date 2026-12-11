// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.adjustTicketInfo()
// returns false for a closure whose epoch is before the trader's startEpoch, without
// incrementing adjustmentsMade. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/48701-bypass-internaladjustment-by-using-past-closures-ottersec-no.sol";

// Patch verification for finding 48701 (Abacus, OtterSec: past closures fill the
// adjustment quota). The control (the attack succeeds on the original code) is the
// PoC's own test, test/48701-bypass-internaladjustment-by-using-past-closures-ottersec-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48701PatchTest is Test {
    /// Same attack, patched Vault: the three past ids no longer count, so after the two
    /// profitable closures adjustmentsMade is 5, not 8, and sell() reverts with "open".
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Asset asset = exploit.asset();
        Vault vault = exploit.vault();
        assertEq(asset.balanceOf(address(vault)), 120 ether, "setup: vault holds 120");

        vm.expectRevert(bytes("open"));
        exploit.run();

        // Nothing was paid out: the vault keeps all 120 ether, the seller holds nothing.
        assertEq(asset.balanceOf(address(vault)), 120 ether, "vault intact");
        assertEq(asset.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(vault.withdrawn(), 0, "no withdrawal recorded");
    }

    /// Past ids are ignored by the patched vault even when submitted, and a profitable
    /// subset of the in-range closures cannot fill the quota.
    function test_patched_pastClosuresDoNotCount() public {
        Asset asset = new Asset();
        Vault vault = new Vault(asset, false);
        vault.loadClosures();
        vault.buy(address(this), 1);
        assertFalse(vault.adjustTicketInfo(address(this), 1, 1), "past A ignored");
        assertFalse(vault.adjustTicketInfo(address(this), 1, 2), "past B ignored");
        assertFalse(vault.adjustTicketInfo(address(this), 1, 3), "past C ignored");
        assertEq(vault.adjustmentsMade(address(this), 1), 3, "counter unchanged");
        assertTrue(vault.adjustTicketInfo(address(this), 1, 7), "G applied");
        assertTrue(vault.adjustTicketInfo(address(this), 1, 8), "H applied");
        assertEq(vault.adjustmentsMade(address(this), 1), 5, "5 of 8");
        vm.expectRevert(bytes("open"));
        vault.sell(address(this), 1);
    }

    /// The honest flow still works: adjusting all five in-range closures (three losses,
    /// two profits) fills the quota and the seller receives the fair 90 ether.
    function test_patched_honestSellerGetsFairValue() public {
        Asset asset = new Asset();
        Vault vault = new Vault(asset, false);
        vault.loadClosures();
        vault.buy(address(this), 1);
        for (uint256 id = 4; id <= 8; id++) {
            assertTrue(vault.adjustTicketInfo(address(this), 1, id), "in-range applied");
        }
        assertEq(vault.adjustmentsMade(address(this), 1), 8, "quota met");
        (, , uint256 value) = vault.traderProfile(address(this), 1);
        assertEq(value, 90 ether, "100 - 30 + 20");
        uint256 got = vault.sell(address(this), 1);
        assertEq(got, 90 ether, "fair payout");
        assertEq(asset.balanceOf(address(this)), 90 ether, "seller paid 90");
        assertEq(asset.balanceOf(address(vault)), 30 ether, "losses stay in the vault");
    }
}
