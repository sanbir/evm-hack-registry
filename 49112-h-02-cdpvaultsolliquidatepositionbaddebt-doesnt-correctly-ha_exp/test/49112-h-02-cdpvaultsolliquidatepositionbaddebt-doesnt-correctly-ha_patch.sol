// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff), with LoopFi's shipped fix
// (LoopFi/loop-contracts commit 4e5f126, "fix c4-2"):
//   - CDPVault.liquidatePositionBadDebt passes debtData.accruedInterest as the profit
//     (the old `repayAmount - debt` profit is gone); loss stays total debt - repayment.
//   - PoolV3.repayCreditAccount books profit and loss independently (`if`, not `else if`).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/49112-h-02-cdpvaultsolliquidatepositionbaddebt-doesnt-correctly-ha.sol";

// Patch verification for finding 49112 (LoopFi C4 2024-10 H-02).
// The control (60 treasury shares burned, LP paid 957.446808510638297872 on the original
// code) is the PoC's own test,
// test/49112-h-02-cdpvaultsolliquidatepositionbaddebt-doesnt-correctly-ha_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49112PatchTest is Test {
    uint256 internal constant VULN_PAYOUT = 957446808510638297872; // 1000 * 900 / 940
    uint256 internal constant PATCHED_PAYOUT = 911854103343465045592; // 1000 * 900 / 987

    /// Same run, patched code: the pool mints 50 shares for the interest and burns 63 for
    /// the 60 loss, so the treasury keeps 87 shares (not 40). The exploit's check that the
    /// profit was booked as 0 fails and the run reverts. Replaying the same steps without
    /// that check shows the LP is paid 911.85, not 957.45.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PoolV3 pool = e.pool();
        CDPVault vault = e.vault();
        Asset asset = e.asset();
        address treasury = address(e.treasury());

        vm.expectRevert(bytes("profit"));
        e.run();

        // Rolled back: the LP holds no redeemed assets, the treasury is untouched.
        assertEq(asset.balanceOf(address(e)), 0, "lp paid nothing");
        assertEq(e.payout(), 0, "no payout recorded");

        // The same state and calls (seed 1000/900/100, open 100/50/90, liquidate, redeem 900),
        // without the exploit's require(buggy value) checks.
        pool.seed(address(this), 900 ether, 100 ether, 1000 ether);
        vault.open(100 ether, 50 ether, 90 ether);
        vault.liquidatePositionBadDebt();
        assertEq(vault.lastLoss(), 60 ether, "loss is still total debt - repayment");
        assertEq(vault.lastProfit(), 50 ether, "interest booked as profit");
        assertEq(pool.balanceOf(treasury), 87 ether, "treasury: +50 minted, -63 burned");
        assertEq(pool.totalSupply(), 987 ether, "supply");

        uint256 payout = pool.redeem(900 ether);
        assertEq(payout, PATCHED_PAYOUT, "lp payout");
        assertLt(payout, VULN_PAYOUT, "lp no longer takes the 50 extra treasury shares");
        assertEq(asset.balanceOf(address(this)), PATCHED_PAYOUT, "lp balance");
        console2.log("treasury shares after liquidation", pool.balanceOf(treasury));
        console2.log("lp payout for 900 shares", payout);
    }

    /// The patched pool still books a lone profit, a lone loss and the capped loss path.
    function test_patched_poolBooksProfitAndLossIndependently() public {
        Asset asset = new Asset();
        Treasury treasury = new Treasury();
        PoolV3 pool = new PoolV3(asset, address(treasury));
        pool.seed(address(this), 900 ether, 100 ether, 1000 ether);

        pool.repayCreditAccount(0, 50 ether, 0); // profit only: mint 50 shares at price 1
        assertEq(pool.balanceOf(address(treasury)), 150 ether, "profit minted");
        assertEq(pool.totalSupply(), 1050 ether, "supply after mint");

        pool.repayCreditAccount(0, 0, 60 ether); // loss only: burn 60 * 1050 / 1000 = 63
        assertEq(pool.balanceOf(address(treasury)), 87 ether, "loss burned");
        assertEq(pool.totalSupply(), 987 ether, "supply after burn");

        pool.repayCreditAccount(0, 0, 10_000 ether); // loss above the buffer: capped at 87
        assertEq(pool.balanceOf(address(treasury)), 0, "burn capped at treasury balance");
        assertEq(pool.totalSupply(), 900 ether, "only LP shares left");

        uint256 payout = pool.redeem(900 ether);
        assertEq(payout, 1000 ether, "LP redeems the whole pool");
        assertEq(asset.balanceOf(address(this)), 1000 ether, "lp balance");
    }

    /// A bad-debt liquidation where the collateral covers the principal but not all the
    /// interest: interest is minted as profit, the 30 shortfall is burned, the liquidator
    /// gets the collateral and the LP can still redeem.
    function test_patched_liquidationWithPartialInterestCover() public {
        Exploit e = new Exploit();
        PoolV3 pool = e.pool();
        CDPVault vault = e.vault();
        address treasury = address(e.treasury());

        pool.seed(address(this), 900 ether, 100 ether, 1000 ether);
        vault.open(100 ether, 50 ether, 120 ether);
        vault.liquidatePositionBadDebt();

        assertEq(vault.lastLoss(), 30 ether, "150 - 120");
        assertEq(vault.lastProfit(), 50 ether, "interest");
        // +50 shares, then -30 * 1050 / 1000 = -31.5 shares
        assertEq(pool.balanceOf(treasury), 118.5 ether, "treasury net gain");
        assertEq(e.collateral().balanceOf(address(this)), 120 ether, "liquidator gets the collateral");
        assertEq(vault.positionCollateral(), 0, "position emptied");

        uint256 payout = pool.redeem(900 ether);
        assertEq(payout, uint256(1000 ether) * 900 ether / 1018.5 ether, "lp payout");
    }
}
