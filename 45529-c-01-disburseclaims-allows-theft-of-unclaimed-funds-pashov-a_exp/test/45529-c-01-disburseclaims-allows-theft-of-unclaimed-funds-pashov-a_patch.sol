// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FundingVault keeps a running
// totalUnclaimed (booked to some period, not yet paid). disburseClaims books only the
// balance above it to the current period, and claim releases what it pays.
import {Exploit, ClaimToken, FundingVault, Claimant} from
    "../patch/src/test/45529-c-01-disburseclaims-allows-theft-of-unclaimed-funds-pashov-a.sol";

// Patch verification for finding 45529 (GammaSwap C-01, disburseClaims allows theft of
// unclaimed funds). The control (the attack succeeds on the original code) is the PoC's own
// test, test/45529-c-01-disburseclaims-allows-theft-of-unclaimed-funds-pashov-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45529PatchTest is Test {
    /// Same attack, patched vault: period 3 is booked at the 500 of new rewards, not the
    /// 1500 balance, so run()'s own check reverts and nobody takes Alice's 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FundingVault vault = e.vault();
        ClaimToken token = e.token();
        assertEq(vault.totalClaimable(2), 1000 ether, "setup: period 2 owes Alice 1000");
        assertEq(token.balanceOf(address(vault)), 1500 ether, "setup: 1000 unclaimed + 500 new");

        vm.expectRevert(bytes("period 3 booked the old funds"));
        e.run();

        assertEq(vault.totalClaimable(3), 0, "run rolled back");
        assertEq(token.balanceOf(address(vault)), 1500 ether, "vault keeps all 1500");
        assertEq(token.balanceOf(address(e)), 0, "bob took nothing");
        assertEq(vault.paid(address(e)), 0, "bob paid 0");
        assertEq(vault.paid(address(e.carol())), 0, "carol paid 0");
        assertEq(vault.paid(address(e.alice())), 0, "alice not yet claimed");
        assertFalse(vault.hasClaimed(2, address(e.alice())), "alice can still claim");

        // Alice's 1000 is still there for her.
        e.alice().claim(2);
        assertEq(vault.paid(address(e.alice())), 1000 ether, "alice gets her 1000");
    }

    /// The PoC's own scenario through the patched disburseClaims(): period 3 is booked at
    /// the new 500, Bob gets his fair 100, Carol 400, and Alice still gets her 1000.
    function test_patched_disburseBooksOnlyNewRewards() public {
        Exploit e = new Exploit();
        FundingVault vault = e.vault();
        ClaimToken token = e.token();

        vm.prank(address(e)); // the Exploit is the vault's manager
        vault.disburseClaims();
        assertEq(vault.totalClaimable(3), 500 ether, "period 3 = new rewards only");
        assertEq(vault.totalUnclaimed(), 1500 ether, "1000 owed to period 2 + 500 to period 3");

        vm.prank(address(e)); // Bob
        vault.claim(3);
        e.carol().claim(3);
        e.alice().claim(2);

        assertEq(vault.paid(address(e)), 100 ether, "bob fair share");
        assertEq(token.balanceOf(address(e)), 100 ether, "bob balance");
        assertEq(vault.paid(address(e.carol())), 400 ether, "carol fair share");
        assertEq(vault.paid(address(e.alice())), 1000 ether, "alice whole");
        assertEq(token.balanceOf(address(vault)), 0, "everything owed was paid");
        assertEq(vault.totalUnclaimed(), 0, "no reservation left");
    }

    /// Disbursing again in the same period adds only tokens that arrived since, and a
    /// period disbursed after everyone claimed gets the full new amount.
    function test_patched_repeatDisburseAndNextPeriod() public {
        ClaimToken token = new ClaimToken();
        FundingVault vault = new FundingVault(address(token), address(this));
        Claimant alice = new Claimant(vault);
        Claimant bob = new Claimant(vault);

        token.mint(address(vault), 1000 ether);
        vault.setPeriod(1);
        vault.setWeight(1, address(alice), 1);
        vault.setWeight(1, address(bob), 1);
        vault.disburseClaims();
        vault.disburseClaims(); // nothing new arrived: booking unchanged
        assertEq(vault.totalClaimable(1), 1000 ether, "no double booking");
        token.mint(address(vault), 200 ether);
        vault.disburseClaims(); // late rewards for the same period are added
        assertEq(vault.totalClaimable(1), 1200 ether, "late rewards added");

        alice.claim(1);
        bob.claim(1);
        assertEq(vault.paid(address(alice)), 600 ether, "alice half");
        assertEq(vault.paid(address(bob)), 600 ether, "bob half");
        assertEq(vault.totalUnclaimed(), 0, "period 1 fully paid");

        token.mint(address(vault), 300 ether);
        vault.setPeriod(2);
        vault.setWeight(2, address(bob), 1);
        vault.disburseClaims();
        assertEq(vault.totalClaimable(2), 300 ether, "next period gets the new 300");
        bob.claim(2);
        assertEq(vault.paid(address(bob)), 900 ether, "bob 600 + 300");
    }
}
