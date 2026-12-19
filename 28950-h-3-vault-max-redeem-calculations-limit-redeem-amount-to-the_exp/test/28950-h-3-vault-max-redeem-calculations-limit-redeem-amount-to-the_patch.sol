// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.maxRedeem caps by
// the assets that can leave before an under-target market must shrink, instead of
// min'ing by each market's current collateral. Everything else is the vulnerable file,
// including Exploit.run, which still requires the old cap of 1.
import "../patch/src/test/28950-h-3-vault-max-redeem-calculations-limit-redeem-amount-to-the.sol";

// Patch verification for finding 28950 (Perennial vault maxRedeem).
// The control (the 1-of-2000000 cap on the original code) is the PoC's own test,
// test/28950-h-3-vault-max-redeem-calculations-limit-redeem-amount-to-the_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding28950PatchTest is Test {
    /// Same run, patched vault: maxRedeem is 1999998, so the exploit's check that
    /// the cap is 1 reverts and the deposit is not left stuck in the vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("cap"));
        e.run();

        assertEq(e.redeemed(), 0, "no payout recorded");
        assertEq(e.stuck(), 0, "nothing recorded stuck");
        assertEq(e.vault().lastCap(), 0, "cap write rolled back");
        assertEq(e.vault().totalAssets(), 0, "deposit rolled back");
        assertEq(e.token().balanceOf(address(e)), 0, "depositor holds 0");
        assertEq(e.token().balanceOf(address(e.vault())), 0, "vault does not keep 1999999");
        console2.log("vault balance after revert", e.token().balanceOf(address(e.vault())));
    }

    /// An honest depositor is paid the room above the under-target market, and a
    /// market sitting on its target does not pull that room back down to 1.
    function test_patched_redeemPaysRoomAboveUnderTargetMarket() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        Vault vault = e.vault();

        token.mint(address(this), 2_000_000 ether);
        token.approve(address(vault), 2_000_000 ether);
        vault.deposit(2_000_000 ether);

        uint256 cap = vault.maxRedeem();
        assertEq(cap, 1_999_998 ether, "room above the $1 market");
        assertEq(cap, vault.maxRedeemFair(), "same figure as the control");
        assertGt(cap, 1_000_000 ether, "the at-target market does not set the cap");
        assertGt(cap, 1 ether, "not the current position");

        uint256 paid = vault.redeem(2_000_000 ether);
        assertEq(paid, 1_999_998 ether, "paid the room");
        assertEq(vault.lastCap(), 1_999_998 ether, "stored cap");
        assertEq(vault.lastPaid(), 1_999_998 ether, "stored payout");
        assertEq(token.balanceOf(address(this)), 1_999_998 ether, "user");
        assertEq(token.balanceOf(address(vault)), 2 ether, "vault keeps the collateral market 1 still holds");
        assertEq(vault.totalAssets(), 2 ether, "assets");

        // Fresh vault, smaller deposit. Market 1's collateral is still 1, so the
        // vault must keep 2 and the redeem of 100 pays 98.
        Exploit small = new Exploit();
        small.token().mint(address(this), 100 ether);
        small.token().approve(address(small.vault()), 100 ether);
        small.vault().deposit(100 ether);
        assertEq(small.vault().maxRedeem(), 98 ether, "100 minus the 2 the under-target market needs");
        uint256 paidSmall = small.vault().redeem(100 ether);
        assertEq(paidSmall, 98 ether, "small payout");
        assertEq(small.token().balanceOf(address(small.vault())), 2 ether, "same residual");

        console2.log("cap", cap);
        console2.log("paid", paid);
        console2.log("small paid", paidSmall);
    }
}
