// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenSale.claim no longer
// has require(left > 0, "TokenSale: Nothing to claim"), as the Sherlock finding
// recommends. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/31191-h-2-if-token-does-not-oversell-users-cannot-claim-tax-refund.sol";

// Patch verification for finding 31191 (Zap TokenSale.claim blocks the tax refund when
// the sale did not oversell). The control (the refund is stuck on the original code) is
// the PoC's own test, test/31191-h-2-if-token-does-not-oversell-users-cannot-claim-tax-refund_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding31191PatchTest is Test {
    uint256 internal constant DEPOSIT = 1000 ether;
    uint256 internal constant TAX = 100 ether;
    /// TokenSale.state: totalPrivateSold (low 128 bits) | totalSupplyInValue (high 128 bits).
    bytes32 internal constant STATE_SLOT = bytes32(uint256(5));

    /// Same run, patched TokenSale: claim pays the 100 USDC refund instead of reverting,
    /// so the exploit's check that the claim reverted fails and the run is rolled back.
    /// The same stake, seated again on the same patched sale, is refunded in full.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockUSDC usdc = e.usdc();
        TokenSale sale = e.sale();
        address marketing = address(e.marketing());

        vm.expectRevert(bytes("claim must revert"));
        e.run();

        // The run was rolled back: nothing is stuck in the marketing wallet.
        assertEq(usdc.balanceOf(marketing), 0, "no refund stuck");
        assertEq(usdc.balanceOf(address(e)), 0, "exploit holds no USDC");

        // The same non-oversold stake (1,000 deposit, 100 USDC tax in marketing) on the
        // patched sale: claim succeeds and returns the whole tax.
        usdc.mint(address(this), TAX);
        usdc.approve(address(sale), type(uint256).max);
        sale.seedUnsold(address(this), uint128(DEPOSIT), TAX);
        assertEq(usdc.balanceOf(marketing), TAX, "100 USDC tax seated");
        assertEq(usdc.balanceOf(address(this)), 0, "investor paid the tax");

        sale.claim();

        assertEq(usdc.balanceOf(address(this)), TAX, "investor refunded 100 USDC");
        assertEq(usdc.balanceOf(marketing), 0, "marketing wallet paid out");
        (uint128 amount, uint120 share, bool claimed,) = sale.stakes(address(this));
        assertEq(amount, DEPOSIT, "deposit unchanged");
        assertEq(share, DEPOSIT, "not oversold: share is the full deposit");
        assertTrue(claimed, "claim recorded");
        console2.log("patched refund (USDC wei)");
        console2.log(usdc.balanceOf(address(this)));
    }

    /// An oversold sale still works as before: the investor gets the unallocated surplus
    /// and the tax refund, and the share is cut to the supply rate.
    function test_patched_oversoldClaimPaysSurplusAndRefund() public {
        (MockUSDC usdc, TokenSale sale, Marketing marketing) = _freshSale();
        usdc.mint(address(this), TAX);
        usdc.approve(address(sale), type(uint256).max);
        sale.seedUnsold(address(this), uint128(DEPOSIT), TAX);

        // Oversold 2x: 2,000 sold against 1,000 of supply in value.
        vm.store(address(sale), STATE_SLOT, bytes32((uint256(DEPOSIT) << 128) | (2 * DEPOSIT)));
        usdc.mint(address(sale), 500 ether); // the unallocated half of the deposit, held by the sale

        sale.claim();

        (, uint120 share, bool claimed,) = sale.stakes(address(this));
        assertEq(share, 500 ether, "share cut to the 0.5 rate");
        assertTrue(claimed, "claim recorded");
        assertEq(usdc.balanceOf(address(this)), 500 ether + TAX, "500 surplus + 100 tax refund");
        assertEq(usdc.balanceOf(address(sale)), 0, "surplus paid out");
        assertEq(usdc.balanceOf(address(marketing)), 0, "tax refunded");
    }

    /// Removing the surplus check does not open a second claim or a claim without a deposit.
    function test_patched_claimGuardsStillHold() public {
        (MockUSDC usdc, TokenSale sale,) = _freshSale();
        usdc.mint(address(this), TAX);
        usdc.approve(address(sale), type(uint256).max);
        sale.seedUnsold(address(this), uint128(DEPOSIT), TAX);

        sale.claim();
        assertEq(usdc.balanceOf(address(this)), TAX, "first claim refunds 100 USDC");

        vm.expectRevert(bytes("TokenSale: Already Claimed"));
        sale.claim();
        assertEq(usdc.balanceOf(address(this)), TAX, "no second refund");

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("TokenSale: No Deposit"));
        sale.claim();
    }

    function _freshSale() internal returns (MockUSDC usdc, TokenSale sale, Marketing marketing) {
        usdc = new MockUSDC();
        MockAdmin admin = new MockAdmin();
        MockStaking staking = new MockStaking();
        marketing = new Marketing();
        sale = new TokenSale(address(usdc), address(admin), address(staking), address(marketing));
    }
}
