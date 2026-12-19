// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Exchange.liquidate burns
// the powerPerp value of the collateral actually transferred when the underwater cap
// binds, and still burns debtRepaying on a solvent liquidation. Everything else is
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur.sol";

// Patch verification for finding 20224 (Exchange._liquidate over-burns powerPerp).
// The control (the over-burn happens on the original code) is the PoC's own test,
// test/20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur_exp.sol.
//
// Run offline: forge test --offline -vv
contract PolynomialOverBurnPatchTest is Test {
    uint256 internal constant DEBT = 1000e18;
    uint256 internal constant COLL = 500e18;
    uint256 internal constant MARK = 1e18;
    uint256 internal constant COLL_PRICE = 0.25e18;
    // 500e18 * 0.25e18 / 1e18
    uint256 internal constant FAIR_BURN = 125e18;

    /// Same run, patched exchange: the liquidator is charged 125e18 powerPerp, so the
    /// exploit's check that the full 1000e18 was burned reverts and nothing is taken.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Liquidator liq = e.liquidator();
        MockERC20 pp = e.powerPerp();
        MockERC20 coll = e.collateral();

        assertEq(pp.balanceOf(address(liq)), DEBT, "setup: liquidator funded");
        assertEq(coll.balanceOf(address(liq)), 0, "setup: no collateral yet");

        vm.expectRevert(bytes("did not burn full debtRepaying"));
        e.run();

        assertEq(pp.balanceOf(address(liq)), DEBT, "burn rolled back");
        assertEq(coll.balanceOf(address(liq)), 0, "collateral transfer rolled back");

        // The same liquidation, without the exploit's require, charges the fair amount.
        liq.liquidate(1, DEBT);
        uint256 burned = DEBT - pp.balanceOf(address(liq));
        uint256 received = coll.balanceOf(address(liq));
        assertEq(burned, FAIR_BURN, "burned collateral value, not 1000e18");
        assertEq(received, COLL, "received the capped 500e18");
        assertEq(pp.balanceOf(address(liq)), DEBT - FAIR_BURN, "liquidator keeps 875e18");
        assertEq(burned * MARK, received * COLL_PRICE, "burn matches collateral value");
        assertLt(burned, DEBT, "did not burn the full debt");

        console2.log("patched burn");
        console2.log(burned);
        console2.log("collateral received");
        console2.log(received);
    }

    /// A solvent liquidation still burns exactly the debt and pays the 10% bonus.
    /// A partial repayment on a healthy short does the same for that slice.
    function test_patched_solventLiquidationBurnsDebtAndPaysBonus() public {
        MockERC20 coll = new MockERC20("sUSD", "sUSD");
        MockERC20 pp = new MockERC20("powerPerp", "pPWR");
        ShortToken st = new ShortToken();
        ShortCollateral sc = new ShortCollateral(st);
        LiquidityPool pool = new LiquidityPool();
        Exchange ex = new Exchange(st, sc, pool, pp, coll);
        st.setExchange(address(ex));
        sc.setExchange(address(ex));
        assertEq(sc.markPrice(), 1e18, "mark");
        assertEq(sc.collateralPrice(), 1e18, "collateral price");

        coll.mint(address(this), 200e18);
        coll.approve(address(ex), 200e18);
        uint256 id = ex.openShort(address(this), 100e18, 200e18);

        address liq = address(0xBEEF);
        pp.mint(liq, 100e18);
        vm.prank(liq);
        ex.liquidate(id, 100e18);

        assertEq(pp.balanceOf(liq), 0, "burned the 100e18 debt");
        assertEq(coll.balanceOf(liq), 110e18, "100 claim + 10 bonus");
        ShortToken.ShortPosition memory closed = st.getPosition(id);
        assertEq(closed.shortAmount, 0, "short closed");
        assertEq(closed.collateralAmount, 90e18, "200 - 110 left on the position");
        assertEq(pool.hedgedAmount(), 100e18, "hedge reduced by the debt");

        coll.mint(address(this), 5000e18);
        coll.approve(address(ex), 5000e18);
        uint256 id2 = ex.openShort(address(this), 1000e18, 5000e18);
        address liq2 = address(0xCAFE);
        pp.mint(liq2, 200e18);
        vm.prank(liq2);
        ex.liquidate(id2, 200e18);

        assertEq(pp.balanceOf(liq2), 0, "partial burn equals the 200e18 repaid");
        assertEq(coll.balanceOf(liq2), 220e18, "200 claim + 10 bonus");
        ShortToken.ShortPosition memory openPos = st.getPosition(id2);
        assertEq(openPos.shortAmount, 800e18, "800 short remains");
        assertEq(openPos.collateralAmount, 4780e18, "5000 - 220 collateral remains");
        assertEq(pool.hedgedAmount(), 300e18, "hedge includes the partial debt");

        console2.log("solvent collateral out");
        console2.log(coll.balanceOf(liq));
        console2.log("partial collateral out");
        console2.log(coll.balanceOf(liq2));
    }
}
