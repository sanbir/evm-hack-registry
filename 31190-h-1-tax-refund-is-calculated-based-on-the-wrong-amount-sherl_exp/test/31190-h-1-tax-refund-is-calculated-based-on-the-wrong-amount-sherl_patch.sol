// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): in TokenSale.claim, when the
// tax-free allocation is below the share, the refund base is left + taxFreeAllc, as the
// Sherlock recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/31190-h-1-tax-refund-is-calculated-based-on-the-wrong-amount-sherl.sol";

// Patch verification for finding 31190 (TokenSale.claim refunds tax on `left` only).
// The control (the short refund happens on the original code) is the PoC's own test,
// test/31190-h-1-tax-refund-is-calculated-based-on-the-wrong-amount-sherl_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding31190PatchTest is Test {
    uint256 internal constant DEPOSIT = 1000 ether;
    uint256 internal constant LEFT = 500 ether;
    uint256 internal constant TAX_PAID = 100 ether;
    uint256 internal constant FAIR_REFUND = 90 ether;

    /// Same run, patched TokenSale: claim pays the 90 USDC refund, so the exploit's check
    /// that it was paid the short 50 USDC fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockUSDC usdc = e.usdc();
        TokenSale sale = e.sale();
        address marketing = address(e.marketing());

        vm.expectRevert(bytes("paid refund"));
        e.run();

        // Nothing from the run persists: no short refund was recorded or paid.
        assertEq(e.paidRefund(), 0, "no short refund recorded");
        assertEq(usdc.balanceOf(marketing), 0, "marketing kept nothing");
        assertEq(usdc.balanceOf(address(e)), 0, "investor balance rolled back");

        // The same post-deposit state, claimed by this test as the investor, is refunded in full:
        // 500 USDC left plus (500 + 400) * 100 / 1000 = 90 USDC of tax.
        usdc.mint(address(this), TAX_PAID + LEFT);
        usdc.approve(address(sale), type(uint256).max);
        sale.seedOversold(address(this), uint128(DEPOSIT), TAX_PAID, LEFT);
        (uint120 share, uint256 left) = sale.canClaim(address(this));
        assertEq(share, uint120(LEFT), "share 500");
        assertEq(left, LEFT, "left 500");

        sale.claim();

        assertEq(usdc.balanceOf(address(this)), LEFT + FAIR_REFUND, "500 left + 90 refund");
        assertEq(usdc.balanceOf(marketing), TAX_PAID - FAIR_REFUND, "marketing keeps the 10 USDC tax on the taxed share");
        console2.log("patched refund (USDC wei)");
        console2.log(TAX_PAID - usdc.balanceOf(marketing));
    }

    /// The patched claim still works for honest investors: the full-refund branch is
    /// unchanged, the partial refund never exceeds the tax paid, and a stake claims once.
    function test_patched_claimRefundsStayWithinTaxPaid() public {
        // 1) Tax-free allocation covers the share: deposit 800, share 400, tax-free 400 -> all 80 USDC back.
        (MockUSDC usdc1, TokenSale sale1, Marketing mkt1) = _sale();
        _seed(usdc1, sale1, 800 ether, 80 ether, 400 ether);
        sale1.claim();
        assertEq(usdc1.balanceOf(address(this)), 400 ether + 80 ether, "full refund branch: left + whole tax");
        assertEq(usdc1.balanceOf(address(mkt1)), 0, "marketing returns the whole tax");

        // 2) A larger stake: deposit 2000, share 1000, left 1000 -> (1000 + 400) * 100 / 1000 = 140 of 200 paid.
        (MockUSDC usdc2, TokenSale sale2, Marketing mkt2) = _sale();
        _seed(usdc2, sale2, 2000 ether, 200 ether, 1000 ether);
        sale2.claim();
        assertEq(usdc2.balanceOf(address(this)), 1000 ether + 140 ether, "left + tax on left and tax-free");
        assertEq(usdc2.balanceOf(address(mkt2)), 60 ether, "tax on the 600 USDC taxed share stays");
        assertLt(200 ether - usdc2.balanceOf(address(mkt2)), 200 ether, "refund below the tax paid");

        // 3) The stake is marked claimed and cannot be claimed again.
        (,, bool claimed,) = sale2.stakes(address(this));
        assertTrue(claimed, "claimed");
        vm.expectRevert(bytes("TokenSale: Already Claimed"));
        sale2.claim();
    }

    function _sale() internal returns (MockUSDC usdc, TokenSale sale, Marketing mkt) {
        usdc = new MockUSDC();
        mkt = new Marketing();
        sale = new TokenSale(address(usdc), address(new MockAdmin()), address(new MockStaking()), address(mkt));
    }

    function _seed(MockUSDC usdc, TokenSale sale, uint256 deposit, uint256 taxPaid, uint256 left) internal {
        usdc.mint(address(this), taxPaid + left);
        usdc.approve(address(sale), type(uint256).max);
        sale.seedOversold(address(this), uint128(deposit), taxPaid, left);
    }
}
