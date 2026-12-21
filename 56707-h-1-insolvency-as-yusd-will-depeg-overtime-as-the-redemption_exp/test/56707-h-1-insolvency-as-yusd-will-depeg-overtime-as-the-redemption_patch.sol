// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): approveRedeemRequest
// computes the insurance fee first and quotes collateral from burnAmount, as
// Sherlock H-1 recommends. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/56707-h-1-insolvency-as-yusd-will-depeg-overtime-as-the-redemption.sol";

// Patch verification for finding 56707 (redemption collateral sized off the full
// YUSD amount). The control (the overpay happens on the original code) is the
// PoC's own test, test/56707-h-1-insolvency-as-yusd-will-depeg-overtime-as-the-redemption_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56707PatchTest is Test {
    /// Same run, patched minting: collateral is 90, so the exploit's check that
    /// the redeemer received 100 fails and the overpay is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AegisMinting minting = e.minting();
        Token collateral = e.collateral();
        Token yusd = e.yusd();
        Insurance insurance = e.insurance();

        vm.expectRevert(bytes("received 100"));
        e.run();

        // The run was rolled back: the pool still holds the escrowed 100/100.
        assertEq(collateral.balanceOf(address(e)), 0, "redeemer got nothing");
        assertEq(collateral.balanceOf(address(minting)), 100, "pool keeps 100 collateral");
        assertEq(yusd.balanceOf(address(minting)), 100, "escrowed yusd still in the pool");
        assertEq(yusd.balanceOf(address(insurance)), 0, "no fee moved");
        assertEq(minting.shortfall(), 0, "no shortfall recorded");
        assertEq(yusd.totalSupply(), 100, "supply unchanged");

        // The same approval, called directly, pays the fair 90 and leaves 10.
        (uint256 received, uint256 burned, uint256 fee) = minting.approveRedeemRequest(address(this), 100);
        assertEq(received, 90, "fair collateral is 90");
        assertEq(burned, 90, "90 burned");
        assertEq(fee, 10, "fee 10");
        assertEq(collateral.balanceOf(address(this)), 90, "redeemer got 90");
        assertEq(collateral.balanceOf(address(minting)), 10, "10 collateral backs the fee");
        assertEq(yusd.balanceOf(address(insurance)), 10, "fee yusd is backed");
        assertEq(minting.shortfall(), 0, "not short");
        assertEq(yusd.totalSupply(), 10, "only the fee yusd remains");
    }

    /// An honest redemption still works: fee is taken, collateral matches the
    /// burn, leftover collateral backs the fee YUSD, and a zero-fee approval
    /// still pays the full quoted amount.
    function test_patched_redeemPaysBurnAmountAndKeepsFeeBacking() public {
        Token collateral = new Token();
        Token yusd = new Token();
        Insurance insurance = new Insurance();
        AegisMinting minting = new AegisMinting(yusd, collateral, address(insurance), 1000);
        collateral.mint(address(minting), 100);
        yusd.mint(address(minting), 100);

        assertEq(minting.quoteCollateral(100), 100, "raw quote is still 1:1");
        (uint256 burnAmount, uint256 feePreview) = minting._calculateInsuranceFundFeeFromAmount(100, 1000);
        assertEq(burnAmount, 90, "preview burn");
        assertEq(feePreview, 10, "preview fee");

        (uint256 received, uint256 burned, uint256 fee) = minting.approveRedeemRequest(address(this), 100);
        assertEq(received, 90, "paid burnAmount");
        assertEq(burned, 90, "burned 90");
        assertEq(fee, 10, "fee 10");
        assertEq(minting.paidCollateral(), 90, "stored payout");
        assertEq(minting.quoted(), 90, "quoted the burn");
        assertEq(collateral.balanceOf(address(this)), 90, "redeemer 90");
        assertEq(collateral.balanceOf(address(minting)), 10, "pool 10");
        assertEq(yusd.balanceOf(address(insurance)), 10, "insurance 10");
        assertEq(yusd.totalSupply(), 10, "fee remains in supply");
        assertEq(minting.shortfall(), 0, "backed");

        Token collateral0 = new Token();
        Token yusd0 = new Token();
        Insurance insurance0 = new Insurance();
        AegisMinting minting0 = new AegisMinting(yusd0, collateral0, address(insurance0), 0);
        collateral0.mint(address(minting0), 100);
        yusd0.mint(address(minting0), 100);
        (uint256 received0, uint256 burned0, uint256 fee0) = minting0.approveRedeemRequest(address(this), 100);
        assertEq(received0, 100, "zero fee pays the full quote");
        assertEq(burned0, 100, "zero fee burns all");
        assertEq(fee0, 0, "no fee");
        assertEq(collateral0.balanceOf(address(minting0)), 0, "pool empty after full burn");
        assertEq(yusd0.totalSupply(), 0, "nothing left in supply");
        assertEq(minting0.shortfall(), 0, "zero-fee path is balanced");
    }
}
