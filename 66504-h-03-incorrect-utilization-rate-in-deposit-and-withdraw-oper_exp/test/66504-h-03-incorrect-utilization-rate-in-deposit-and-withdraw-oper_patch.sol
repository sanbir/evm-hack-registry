// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateInterestRatesAndLiquidity
// first sets reserve.totalUsage to the accrued debt (normalizedDebt), then computes
// utilization from it. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/66504-h-03-incorrect-utilization-rate-in-deposit-and-withdraw-oper.sol";

// Patch verification for finding 66504 (utilization priced on stale totalUsage).
// The control (the 160 raUSD refund happens on the original code) is the PoC's own test,
// test/66504-h-03-incorrect-utilization-rate-in-deposit-and-withdraw-oper_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66504PatchTest is Test {
    /// Same run, patched pool: the deposit rates on the 800 of accrued debt, so the rate
    /// is 0.4, settle charges the full 320 and refunds nothing. The exploit's check that
    /// it got the stale 0.2 rate fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendingPool pool = e.pool();
        Asset asset = e.asset();
        Supplier supplier = e.supplier();

        vm.expectRevert(bytes("rate"));
        e.run();

        // Rolled back: the borrower holds nothing, the escrow keeps the prepaid 320.
        assertEq(asset.balanceOf(address(e)), 0, "borrower got no refund");
        assertEq(pool.escrow(), 320 ether, "escrow intact");
        assertEq(asset.balanceOf(address(pool)), 1320 ether, "pool balance intact");

        // The same deposit and settle, run outside the exploit, charge the full 320.
        supplier.deposit(address(pool), 1000 ether);
        (uint256 liquidity, uint256 usage, uint256 debt) = pool.reserve();
        assertEq(liquidity, 2000 ether, "liquidity after deposit");
        assertEq(usage, 800 ether, "usage refreshed to accrued debt");
        assertEq(debt, 800 ether, "debt");
        assertEq(pool.currentUsageRate(), 0.4 ether, "util 40%");

        uint256 refund = pool.settle();
        assertEq(pool.interestCharged(), 320 ether, "full interest charged");
        assertEq(refund, 0, "no refund");
        assertEq(asset.balanceOf(address(e)), 0, "borrower received nothing");
        assertEq(pool.escrow(), 320 ether, "320 kept as interest");
        console2.log("patched rate (1e18 = 100%)");
        console2.log(pool.currentUsageRate());
        console2.log("patched interest charged");
        console2.log(pool.interestCharged());
    }

    /// Honest flow on the patched pool: with no accrued interest the rate is the same as
    /// before the fix; with accrued debt the rate follows it; settle still refunds only
    /// the part of the escrow above the interest actually owed.
    function test_patched_depositRatesOnAccruedDebt() public {
        address borrower = makeAddr("borrower");
        Asset asset = new Asset();
        Supplier supplier = new Supplier();
        asset.mint(address(supplier), 2000 ether);

        // 1) totalUsage already equals the debt: the refresh changes nothing.
        LendingPool fresh = new LendingPool(asset, borrower);
        fresh.seed(1000 ether, 400 ether, 400 ether, 0);
        supplier.approve(asset, address(fresh));
        supplier.deposit(address(fresh), 1000 ether);
        assertEq(fresh.currentUsageRate(), 0.2 ether, "400 / 2000, same as unpatched");
        assertEq(asset.balanceOf(address(fresh)), 1000 ether, "deposit pulled");

        // 2) Debt accrued to 800 while usage is still 400; the borrower prepaid 400,
        //    80 more than the 320 owed at the true 40% rate.
        LendingPool accrued = new LendingPool(asset, borrower);
        accrued.seed(1000 ether, 400 ether, 800 ether, 400 ether);
        asset.mint(address(accrued), 1000 ether + 400 ether);
        supplier.approve(asset, address(accrued));
        supplier.deposit(address(accrued), 1000 ether);
        (, uint256 usage,) = accrued.reserve();
        assertEq(usage, 800 ether, "usage = accrued debt");
        assertEq(accrued.currentUsageRate(), 0.4 ether, "800 / 2000");

        uint256 refund = accrued.settle();
        assertEq(accrued.interestCharged(), 320 ether, "800 * 40%");
        assertEq(refund, 80 ether, "only the overpayment is refunded");
        assertEq(asset.balanceOf(borrower), 80 ether, "borrower gets 80");
        assertEq(accrued.escrow(), 320 ether, "320 kept as interest");
    }
}
