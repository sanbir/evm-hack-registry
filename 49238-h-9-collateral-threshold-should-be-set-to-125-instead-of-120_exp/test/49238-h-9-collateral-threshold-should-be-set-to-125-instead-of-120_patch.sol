// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool.COLLATERAL_THRESHOLD is
// 1_250_000 (125%) instead of 1_200_000 (120%), as Sherlock issue 895 recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/49238-h-9-collateral-threshold-should-be-set-to-125-instead-of-120.sol";

// Patch verification for finding 49238 (Plaza Pool.getRedeemAmount, 120% threshold cliff).
// The control (leverage loses 28 when TVL rises from 1190 to 1210 on the original code) is
// the PoC's own test, test/49238-h-9-collateral-threshold-should-be-set-to-125-instead-of-120_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49238PatchTest is Test {
    // The report's pool: bond supply 10, leverage supply 10, ETH price 1, oracle decimals 0,
    // no market rate. A full leverage redemption is quoted, as in Exploit._quote.
    function _lev(Pool pool, uint256 reserves) internal pure returns (uint256) {
        return pool.getRedeemAmount(Pool.TokenType.LEVERAGE, 10, 10, 10, reserves, 1, 0, 0);
    }

    function _bond(Pool pool, uint256 deposit, uint256 reserves) internal pure returns (uint256) {
        return pool.getRedeemAmount(Pool.TokenType.BOND, deposit, 10, 10, reserves, 1, 0, 0);
    }

    /// Same run, patched Pool: TVL 1210 (121%) stays on the 20% leverage curve and pays 242,
    /// more than the 238 at TVL 1190. The run's `loss = levBefore - levAfter` underflows
    /// (there is no loss), so it reverts and nothing is recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Pool pool = e.pool();

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        assertEq(e.levBefore(), 0, "run rolled back");
        assertEq(e.loss(), 0, "no loss recorded");

        // The harm is gone: the leverage claim rises with the collateral.
        uint256 before_ = _lev(pool, 1190);
        uint256 after_ = _lev(pool, 1210);
        assertEq(before_, 238, "TVL 1190: 20% of TVL");
        assertEq(after_, 242, "TVL 1210: still 20% of TVL, not the 210 residual");
        assertGt(after_, before_, "leverage gains when TVL rises");
        assertEq(after_, pool.redeemIfThreshold125(1210), "matches the report's 125% control");
        console2.log("patched leverage claim at TVL 1190 / 1210");
        console2.log(before_);
        console2.log(after_);
    }

    /// The patched curve is continuous at the switch and the leverage claim never falls as
    /// TVL rises from 100% to 150% collateral (the original 120% threshold drops 240 -> 200
    /// between TVL 1200 and 1201).
    function test_patched_leverageCurveContinuousAndMonotonic() public {
        Pool pool = new Pool();
        assertEq(_lev(pool, 1250), 250, "at 125%: 20% of TVL");
        assertEq(_lev(pool, 1260), 260, "above 125%: residual tvl - 1000");
        assertEq(_lev(pool, 1200), 240, "at 120%: 20% of TVL");
        assertEq(_lev(pool, 1201), 240, "just above 120%: still on the 20% curve");

        uint256 prev = _lev(pool, 1000);
        for (uint256 tvl = 1001; tvl <= 1500; tvl++) {
            uint256 cur = _lev(pool, tvl);
            assertGe(cur, prev, "leverage claim never falls as TVL rises");
            prev = cur;
        }
    }

    /// Bond redemptions still use both branches: 80% of TVL when under-collateralised,
    /// the 100 target price when well collateralised; leverage gets the residual above 125%.
    function test_patched_redeemQuotesStillCorrect() public {
        Pool pool = new Pool();
        assertEq(_bond(pool, 1, 1000), 80, "bond at 100%: 80% of TVL / bond supply");
        assertEq(_bond(pool, 1, 2000), 100, "bond at 211%: target price");
        assertEq(_lev(pool, 2000), 1000, "leverage at 200%: tvl - bondSupply * 100");
        assertEq(_lev(pool, 1000), 200, "leverage at 100%: 20% of TVL");

        vm.expectRevert(Pool.ZeroDebtSupply.selector);
        this.quote(pool, 0);
    }

    function quote(Pool pool, uint256 bondSupply) external pure returns (uint256) {
        return pool.getRedeemAmount(Pool.TokenType.LEVERAGE, 10, bondSupply, 10, 1000, 1, 0, 0);
    }
}
