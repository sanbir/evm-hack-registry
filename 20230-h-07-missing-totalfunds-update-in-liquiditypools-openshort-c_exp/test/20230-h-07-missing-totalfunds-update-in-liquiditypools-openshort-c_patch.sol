// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidityPool.openShort
// adds feesCollected - externalFee to totalFunds after it keeps that net fee.
// Everything else is the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/20230-h-07-missing-totalfunds-update-in-liquiditypools-openshort-c.sol";

// Patch verification for finding 20230 (LiquidityPool.openShort omits the net fee
// from totalFunds). The control (the LP is paid only its principal on the original
// code) is the PoC's own test,
// test/20230-h-07-missing-totalfunds-update-in-liquiditypools-openshort-c_exp.sol.
//
// Run offline: forge test --offline -vv
contract MissingTotalFundsUpdatePatchTest is Test {
    /// Same run, patched pool: totalFunds grows by the 1.8e18 net fee, so the
    /// exploit's check that it stayed 50e18 reverts and nothing is left stuck.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        LiquidityPool pool = exploit.pool();
        MockERC20 susd = exploit.susd();
        address lp = exploit.LP();
        address dev = exploit.DEV();

        vm.expectRevert(bytes("totalFunds wrongly changed"));
        exploit.run();

        // The require is inside run(), so the deposit and the short roll back.
        assertEq(exploit.lpRedeemed(), 0, "no redemption recorded");
        assertEq(pool.totalFunds(), 0, "deposit rolled back");
        assertEq(pool.totalSupply(), 0, "no LP tokens left");
        assertEq(pool.balanceOf(lp), 0, "LP holds no tokens");
        assertEq(susd.balanceOf(address(pool)), 0, "net fee not stuck");
        assertEq(susd.balanceOf(lp), 0, "LP received nothing");
        assertEq(susd.balanceOf(dev), 0, "dev fee rolled back");
        assertEq(susd.balanceOf(address(exploit)), exploit.LP_DEPOSIT() + exploit.TRADER_FUNDS(), "mint still with the orchestrator");
        console2.log("patched run reverted; pool sUSD");
        console2.log(susd.balanceOf(address(pool)));
    }

    /// An honest short credits the net fee, and both LPs are paid at that price.
    /// The LP who was in before the short receives principal plus the 1.8e18 fee.
    /// A later depositor buys in at the higher price and is paid back what they put in.
    function test_patched_lpReceivesTheNetFee() public {
        MockERC20 susd = new MockERC20();
        address dev = address(0x2020);
        address lp = address(0x1010);
        address lp2 = address(0x3030);
        LiquidityPool pool = new LiquidityPool(susd, dev);

        susd.mint(address(this), 50e18 + 100e18 + 51.8e18);
        susd.approve(address(pool), type(uint256).max);

        pool.deposit(50e18, lp);
        assertEq(pool.totalFunds(), 50e18, "deposit booked");
        assertEq(pool.balanceOf(lp), 50e18, "shares at price 1");
        assertEq(pool.getTokenPrice(), 1e18, "price before the short");

        uint256 fees = pool.orderFee(100e18);
        uint256 externalFee = (fees * pool.devFee()) / 1e18;
        uint256 netFee = fees - externalFee;
        assertEq(fees, 2e18, "order fee");
        assertEq(externalFee, 0.2e18, "dev cut");
        assertEq(netFee, 1.8e18, "net fee");

        pool.openShort(100e18);

        assertEq(pool.totalFunds(), 51.8e18, "net fee credited");
        assertEq(pool.usedFunds(), 0, "usedFunds untouched");
        assertEq(susd.balanceOf(address(pool)), 51.8e18, "pool cash is the net fee plus principal");
        assertEq(pool.totalFunds() - pool.usedFunds(), susd.balanceOf(address(pool)), "accounting matches cash");
        assertEq(susd.balanceOf(dev), 0.2e18, "dev paid");
        assertEq(pool.getTokenPrice(), 1.036e18, "price includes the fee");

        // A new LP pays the fee-inclusive price, so the first LP is not diluted.
        pool.deposit(51.8e18, lp2);
        assertEq(pool.balanceOf(lp2), 50e18, "second LP bought 50 shares");
        assertEq(pool.totalFunds(), 103.6e18, "second deposit booked on top of the fee");
        assertEq(pool.getTokenPrice(), 1.036e18, "price unchanged by a fair deposit");

        uint256 first = pool.withdraw(lp);
        uint256 second = pool.withdraw(lp2);

        assertEq(first, 51.8e18, "first LP gets principal plus the net fee");
        assertEq(second, 51.8e18, "second LP gets its deposit back");
        assertEq(susd.balanceOf(lp), 51.8e18, "first LP paid");
        assertEq(susd.balanceOf(lp2), 51.8e18, "second LP paid");
        assertEq(susd.balanceOf(address(pool)), 0, "pool empty");
        assertEq(pool.totalSupply(), 0, "supply burned");
        assertEq(pool.totalFunds(), 0, "funds cleared");
        console2.log("first LP redeemed");
        console2.log(first);
        console2.log("second LP redeemed");
        console2.log(second);
    }
}
