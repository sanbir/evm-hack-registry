// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): in executeInstantRedemption,
// when TOKEN_OUT_SY == BORROW_TOKEN, the redeemed amount is checked against the caller's
// minPurchaseAmount (`require(minPurchaseAmount <= netTokenOut, "Slippage")`), the fix
// Notional shipped in leveraged-vaults PR #99. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {
    Asset,
    Exploit,
    MockMarket,
    MockSY,
    PendlePrincipalToken,
    PtToken,
    Terms
} from "../patch/src/test/35124-h-11-lack-of-slippage-control-on-redeempt-function-sherlock.sol";

// Patch verification for finding 35124 (no slippage control on PendlePrincipalToken._redeemPT).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35124-h-11-lack-of-slippage-control-on-redeempt-function-sherlock_exp.sol.
//
// Run offline: cd 35124-h-11-lack-of-slippage-control-on-redeempt-function-sherlock_exp && forge test --offline -vv
contract Finding35124PatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address constant EXPLOIT = 0x15452EC016c4dc8c549E7fe6Ff4b26324Ea8b7A4;

    function _deploy() internal returns (Exploit e) {
        vm.setNonce(ATTACKER, 1);
        vm.prank(ATTACKER);
        e = new Exploit();
    }

    /// Same attack, patched vault: the searcher still moves the SY pool to 0.7 and the
    /// pool still pays 700, but the vault now compares that with the user's 1,000 minimum
    /// and reverts, so nobody is paid and the vault keeps its 1,000 PT.
    function test_patched_exploitBlocked() public {
        Exploit e = _deploy();
        assertEq(address(e), EXPLOIT, "exploit");
        Asset asset = e.asset();
        PendlePrincipalToken vault = e.vault();

        vm.expectRevert(bytes("Slippage"));
        e.run();

        assertEq(asset.balanceOf(Terms.USER), 0, "user not paid a short fill");
        assertEq(asset.balanceOf(address(e)), 0, "searcher skimmed nothing");
        assertEq(asset.totalSupply(), 0, "no TOKEN minted");
        assertEq(e.pt().balanceOf(address(vault)), Terms.SHARES, "vault keeps its PT");
        assertEq(e.sy().tokenPerSy(), Terms.FAIR, "pool move rolled back");
        assertEq(vault.ignoredMin(), 0, "no redemption recorded");
    }

    /// Honest redemption at the fair price: the user's 1,000 minimum is met and paid in full.
    function test_patched_fairRedemptionPaysMinimum() public {
        Exploit e = _deploy();
        PendlePrincipalToken vault = e.vault();

        uint256 got = vault.executeInstantRedemption(Terms.USER, Terms.SHARES, Terms.MIN_OUT);

        assertEq(got, Terms.MIN_OUT, "full fill");
        assertEq(e.asset().balanceOf(Terms.USER), Terms.MIN_OUT, "user paid 1,000");
        assertEq(e.asset().balanceOf(address(e)), 0, "no skim");
        assertEq(vault.ignoredMin(), Terms.MIN_OUT, "minimum recorded");
        assertEq(e.pt().balanceOf(address(vault)), 0, "PT redeemed");
    }

    /// The check is a minimum, not a fixed rate: a caller who accepts a worse price
    /// (minimum 700 at a 0.7 pool) still redeems, and a minimum 1 wei above the fill reverts.
    function test_patched_minimumIsHonouredAtBoundary() public {
        Exploit e = _deploy();
        PendlePrincipalToken vault = e.vault();
        e.sy().setTokenPerSy(Terms.WORSE);

        vm.expectRevert(bytes("Slippage"));
        vault.executeInstantRedemption(Terms.USER, Terms.SHARES, Terms.RECEIVED + 1);

        uint256 got = vault.executeInstantRedemption(Terms.USER, Terms.SHARES, Terms.RECEIVED);
        assertEq(got, Terms.RECEIVED, "accepted fill");
        assertEq(e.asset().balanceOf(Terms.USER), Terms.RECEIVED, "user paid 700 as agreed");
    }
}
