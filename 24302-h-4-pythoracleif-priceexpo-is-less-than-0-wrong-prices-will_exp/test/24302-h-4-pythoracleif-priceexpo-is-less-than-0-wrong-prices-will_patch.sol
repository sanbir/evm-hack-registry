// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PythOracle._recordPrice
// scales by 10^(6+expo), the conversion Equilibria shipped in perennial-v2#53.
// PythOracleFixed and the Exploit are unchanged.
import {
    CollateralToken,
    Exploit,
    LendingPool,
    PythOracle,
    PythOracleFixed,
    PythStructs,
    UsdToken
} from "../patch/src/test/24302-h-4-pythoracleif-priceexpo-is-less-than-0-wrong-prices-will.sol";

// Patch verification for finding 24302 (PythOracle drops the sign of expo).
// The control (the inflated price borrows 400,000 USDC on the original code) is
// the PoC's own test, test/24302-h-4-pythoracleif-priceexpo-is-less-than-0-wrong-prices-will_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding24302PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant ONE = 1e18;
    uint256 internal constant POOL_USDC = 400_000e6;

    /// Same Exploit.run(), patched oracle: the feed is stored as raw 50, so the
    /// require that it equal 500,000e6 reverts and no USDC moves. The same borrow
    /// against that feed reverts with ltv and the pool keeps 400,000 USDC.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("buggy price"));
        e.run();
        assertEq(e.buggyPrice(), 0, "rolled back");
        assertEq(e.borrowed(), 0, "nothing borrowed");

        (CollateralToken coll, UsdToken usd, PythOracle oracle, LendingPool pool) = _market();
        coll.mint(ATTACKER, ONE);
        usd.mint(address(pool), POOL_USDC);
        vm.startPrank(ATTACKER);
        coll.approve(address(pool), ONE);
        oracle.commit(PythStructs.Price({price: 5, conf: 0, expo: -5, publishTime: 1}));
        assertEq(oracle.recorded(1), 50, "5e-5");
        vm.expectRevert(bytes("ltv"));
        pool.depositAndBorrow(ONE, POOL_USDC);
        vm.stopPrank();

        assertEq(usd.balanceOf(address(pool)), POOL_USDC, "pool keeps 400,000 USDC");
        assertEq(usd.balanceOf(ATTACKER), 0, "attacker received nothing");
        assertEq(coll.balanceOf(ATTACKER), ONE, "collateral returned");
        assertEq(coll.balanceOf(address(pool)), 0, "pool took no collateral");

        console2.log("patched recorded raw");
        console2.log(oracle.recorded(1));
        console2.log("pool usdc");
        console2.log(usd.balanceOf(address(pool)));
    }

    /// The patched oracle still prices a feed and an 80% LTV borrow of that price
    /// succeeds. 5 with expo -5 lends 40 base units. A positive exponent and a
    /// 6+expo < 0 feed take the other branch and match PythOracleFixed.
    function test_patched_fairPriceStillLends() public {
        assertEq(_recorded(5, -5), 50, "5 * 10^-5");
        assertEq(_recorded(5, 2), 500_000_000, "5 * 10^2");
        assertEq(_recorded(500, -8), 5, "500 * 10^-8");
        assertEq(_recorded(5, -5), _fixedRecorded(5, -5), "matches control on the attack feed");
        assertEq(_recorded(5, 2), _fixedRecorded(5, 2), "matches control on a positive expo");
        assertEq(_recorded(500, -8), _fixedRecorded(500, -8), "matches control on the divide branch");

        (CollateralToken coll, UsdToken usd, PythOracle oracle, LendingPool pool) = _market();
        coll.mint(address(this), ONE);
        usd.mint(address(pool), POOL_USDC);
        coll.approve(address(pool), ONE);
        oracle.commit(PythStructs.Price({price: 5, conf: 0, expo: -5, publishTime: 1}));

        pool.depositAndBorrow(ONE, 40);
        assertEq(pool.lastMaxBorrow(), 40, "80% of 0.00005");
        assertEq(usd.balanceOf(address(this)), 40, "dust USDC");
        assertEq(usd.balanceOf(address(pool)), POOL_USDC - 40, "rest stays");
        assertEq(coll.balanceOf(address(pool)), ONE, "collateral posted");

        console2.log("fair max borrow");
        console2.log(pool.lastMaxBorrow());
        console2.log("borrower usdc");
        console2.log(usd.balanceOf(address(this)));
    }

    function _market()
        internal
        returns (CollateralToken coll, UsdToken usd, PythOracle oracle, LendingPool pool)
    {
        coll = new CollateralToken();
        usd = new UsdToken();
        oracle = new PythOracle();
        pool = new LendingPool(coll, usd, oracle);
    }

    function _recorded(int64 price, int32 expo) internal returns (int256) {
        PythOracle oracle = new PythOracle();
        oracle.commit(PythStructs.Price({price: price, conf: 0, expo: expo, publishTime: 1}));
        return oracle.recorded(1);
    }

    function _fixedRecorded(int64 price, int32 expo) internal returns (int256) {
        PythOracleFixed oracle = new PythOracleFixed();
        oracle.commit(PythStructs.Price({price: price, conf: 0, expo: expo, publishTime: 1}));
        return oracle.recorded(1);
    }
}
