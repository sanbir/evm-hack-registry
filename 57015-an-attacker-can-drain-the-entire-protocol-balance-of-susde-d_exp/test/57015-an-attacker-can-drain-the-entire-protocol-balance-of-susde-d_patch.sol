// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): in the yield-phase branch
// of PVault._redeemYield, previewYield is kept in its own variable. The sUSDe transfer
// is still previewWithdraw(assets + yield), but only `assets` (the principal) is
// subtracted from depositedBase, the fix Strata shipped in commit 903d052. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57015-an-attacker-can-drain-the-entire-protocol-balance-of-susde-d.sol";

// Patch verification for finding 57015 (Strata pUSDe yield-phase redemption accounting).
// The control (the attack drains the vault on the original code) is the PoC's own test,
// test/57015-an-attacker-can-drain-the-entire-protocol-balance-of-susde-d_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57015PatchTest is Test {
    /// Same attack, patched vault: the five 1-share redemptions pay 7 sUSDe, not 10, so the
    /// exploit's own check that it took the whole balance fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SUSDe susde = e.susde();

        vm.expectRevert(bytes("attacker did not take all sUSDe"));
        e.run();
        assertEq(susde.balanceOf(address(e)), 0, "run rolled back: attacker holds nothing");
        assertEq(susde.balanceOf(address(e.p())), 0, "nothing was deposited either");

        // The same steps without the exploit's final require: the other depositor's
        // backing stays in the vault and depositedBase falls only by the 5 redeemed.
        SUSDe s2 = new SUSDe();
        PVault p2 = new PVault(s2);
        YVault y2 = new YVault(p2);
        p2.setYVault(address(y2));
        p2.deposit(5); // the other depositor's principal
        p2.deposit(5); // the attacker's principal
        y2.deposit(5);
        p2.startYieldPhase();
        s2.donate(5);
        for (uint256 i = 0; i < 5; i++) {
            y2.redeem(1, address(this));
        }
        console2.log("patched: redeemer sUSDe", s2.balanceOf(address(this)));
        console2.log("patched: vault sUSDe", s2.balanceOf(address(p2)));
        console2.log("patched: depositedBase", p2.depositedBase());
        assertEq(s2.balanceOf(address(this)), 7, "redeemer gets 7, not 10");
        assertEq(s2.balanceOf(address(p2)), 3, "vault keeps 3 sUSDe for the other depositor");
        assertEq(p2.depositedBase(), 5, "base falls only by the 5 principal redeemed");
    }

    /// Honest flow with amounts that round exactly: a yUSDe holder redeems principal plus
    /// all the yield, then the other depositor redeems their principal in full.
    function test_patched_yieldAndPrincipalRedeemCorrectly() public {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        SUSDe susde = new SUSDe();
        PVault p = new PVault(susde);
        YVault y = new YVault(p);
        p.setYVault(address(y));

        vm.prank(alice);
        p.deposit(10);
        vm.prank(bob);
        p.deposit(10);
        vm.prank(bob);
        y.deposit(10);
        p.startYieldPhase();
        susde.donate(20); // 20 sUSDe now redeem for 40 USDe: 20 of yield, all owed to yUSDe

        assertEq(p.previewYield(address(y), 10), 20, "yUSDe's 10 pUSDe carry the 20 yield");
        vm.prank(bob);
        y.redeem(10, bob);
        assertEq(susde.balanceOf(bob), 15, "bob: 15 sUSDe = 10 principal + 20 yield in USDe");
        assertEq(susde.previewRedeem(15), 30, "worth 30 USDe");
        assertEq(p.depositedBase(), 10, "only bob's principal left the base");
        assertEq(susde.balanceOf(address(p)), 5, "alice's backing stays: 5 sUSDe = 10 USDe");

        vm.prank(alice);
        p.redeem(10, alice, alice);
        assertEq(susde.balanceOf(alice), 5, "alice gets 5 sUSDe");
        assertEq(susde.previewRedeem(5), 10, "= her 10 USDe principal");
        assertEq(p.depositedBase(), 0, "base fully redeemed");
        assertEq(susde.balanceOf(address(p)), 0, "vault empty");
        assertEq(p.totalSupply(), 0, "all pUSDe burned");
    }
}
