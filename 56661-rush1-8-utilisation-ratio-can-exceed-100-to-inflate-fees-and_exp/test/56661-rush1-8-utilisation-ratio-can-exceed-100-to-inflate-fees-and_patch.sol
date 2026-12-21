// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeCalculator.calculateFee
// caps utilization at 1e18, the fix Rush Trading shipped in commit 2ba660b.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/56661-rush1-8-utilisation-ratio-can-exceed-100-to-inflate-fees-and.sol";

// Patch verification for finding 56661 (utilization can exceed 100% and inflate the sponsor fee).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56661-rush1-8-utilisation-ratio-can-exceed-100-to-inflate-fees-and_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56661PatchTest is Test {
    uint256 internal constant CAPPED_FEE = 558_092;
    uint256 internal constant CAPPED_PROFIT = 502_282;

    /// Same attack, patched FeeCalculator: utilization is 1e18 rather than 1e31, so
    /// the exploit's check that it saw the inflated ratio reverts and nothing is taken.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        uint256 beforeBal = e.weth().balanceOf(address(this));

        vm.expectRevert(bytes("U"));
        e.run();

        assertEq(e.weth().balanceOf(address(this)), beforeBal, "attacker received nothing");
        assertEq(e.attackerProfit(), 0, "no profit booked");
        assertEq(e.sponsorPaid(), 0, "sponsor not charged");
        assertEq(e.pool().totalAssets(), 1, "pool still holds the 1 wei seed");
        assertEq(e.pool().lastSnapshotTotalAssets(), 1, "snapshot unchanged");
    }

    /// A fresh snapshot still prices the minimum sponsored launch at the small fee,
    /// and the LP can deposit and withdraw through the patched calculator.
    function test_patched_freshSnapshotStillChargesSmallFee() public {
        Exploit e = new Exploit();
        uint256 beforeBal = e.weth().balanceOf(address(this));
        e.runHonest();
        assertLe(e.utilization(), 1e18, "utilization within 100%");
        assertEq(e.sponsorPaid(), 317_097, "honest fee");
        assertEq(e.attackerProfit(), 285_387, "honest lp share");
        assertEq(e.weth().balanceOf(address(this)) - beforeBal, 285_387, "received");
    }

    /// With a stale 1 wei snapshot the patched calculator still serves the launch,
    /// but utilization stops at 100% so the sponsor pays the curve maximum, not ether.
    function test_patched_staleSnapshotChargesCappedFee() public {
        Weth weth = new Weth();
        FeeCalculator fees = new FeeCalculator();
        LiquidityPool pool = new LiquidityPool(weth);
        SponsorRouter router = new SponsorRouter(weth, fees, pool);

        weth.mint(address(this), 1);
        weth.approve(address(pool), 1);
        pool.seed(1, address(0xdead));

        weth.mint(address(this), 1 ether);
        weth.approve(address(pool), 1 ether);
        uint256 shares = pool.deposit(1 ether, address(this));
        assertEq(pool.lastSnapshotTotalAssets(), 1, "stale snapshot");

        weth.mint(address(this), 10 ether);
        weth.approve(address(router), 10 ether);
        router.fundSponsor(10 ether);
        router.chargeSponsored(router.MIN_LIQUIDITY(), router.MIN_DURATION());

        assertEq(fees.lastUtilization(), 1e18, "capped utilization");
        assertEq(router.sponsorPaid(), CAPPED_FEE, "100% curve fee");
        assertEq(router.sponsorBalance(), 10 ether - CAPPED_FEE, "sponsor left");
        assertLt(router.sponsorPaid(), 0.001 ether, "no ether-scale fee");

        uint256 got = pool.withdraw(shares, address(this));
        assertEq(got - 1 ether, CAPPED_PROFIT, "lp share of the capped fee");
        assertEq(weth.balanceOf(address(this)), 1 ether + CAPPED_PROFIT, "deposit returned");
    }
}
