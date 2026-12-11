// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "./UwuLend_First_exp.sol";

// Patch verification for UwuLend #1 (June 2024): sUSDe oracle manipulation.
//
// The fix (patch/fix.diff): sUSDePriceProviderBUniCatch._getPrices() builds its median
// set from the five Curve EMA prices (price_oracle(0)) and the Uniswap V3 TWAP only.
// The five instantaneous Curve spot prices (get_p(0)), which any swap moves inside the
// same transaction, are no longer in the median. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// The attack lives inline in the PoC's test contract UwuLend_First_exp (the test
// contract is the attacker and receives every flash-loan callback). This file deploys a
// fresh copy of that contract as the attacker and calls its unchanged testExploit(), so
// the very same attack runs against both versions of the feed. The copy is placed at a
// fresh address with deployCodeTo: the PoC's own testExploit() currently fails with
// CreateCollision because anvil_state.json already holds code at the addresses its
// helper contracts would be CREATEd at (a pre-existing problem of the state dump).
//
// Run offline: _shared/run_poc.sh 2024-06-UwuLend_First_exp --match-path test/UwuLend_First_patch.sol -vv

interface ISUSDePriceFeed {
    function getPrice() external view returns (uint256);
    function sUSDeScalingFactor() external view returns (uint256);
    function UNI_V3_TWAP_USDT_ORACLE() external view returns (address);
    function getUSDeFraxEMAInUSD() external view returns (uint256, uint256);
    function getUSDeUSDCEMAInUSD() external view returns (uint256, uint256);
    function getUSDeDAIEMAInUSD() external view returns (uint256, uint256);
    function getUSDeCrvUsdEMAInUSD() external view returns (uint256, uint256);
    function getUSDeGhoEMAInUSD() external view returns (uint256, uint256);
}

interface IUwuLendPoolMin {
    function deposit(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external;
    function borrow(address asset, uint256 amount, uint256 interestRateMode, uint16 referralCode, address onBehalfOf)
        external;
    function repay(address asset, uint256 amount, uint256 rateMode, address onBehalfOf) external returns (uint256);
    function getUserAccountData(address user)
        external
        view
        returns (uint256, uint256, uint256, uint256, uint256, uint256);
}

contract UwuLend_First_patch is Test {
    ISUSDePriceFeed constant FEED = ISUSDePriceFeed(0xd252953818bDf8507643c237877020398FA4B2E8);
    string constant PATCHED_RUNTIME = "patch/runtime/0xd252953818bdf8507643c237877020398fa4b2e8.hex";

    IERC20 constant WETH = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IERC20 constant WBTC = IERC20(0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599);
    IERC20 constant DAI = IERC20(0x6B175474E89094C44Da98b954EedeAC495271d0F);
    IERC20 constant sUSDE = IERC20(0x9D39A5DE30e57443BfF2A8307A4256c8797A3497);
    address constant uWETH = 0x67fadbD9Bf8899d7C578db22D7af5e2E500E13e5;
    address constant uWBTC = 0x6Ace5c946a3Abd8241f31f182c479e67A4d8Fc8d;
    address constant uDAI = 0xb95BD0793bCC5524AF358ffaae3e38c3903C7626;
    IUwuLendPoolMin constant pool = IUwuLendPoolMin(0x2409aF0251DCB89EE3Dee572629291f9B087c668);
    IAaveOracle constant uwuPriceOracle = IAaveOracle(0xAC4A2aC76D639E10f2C05a41274c1aF85B772598);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 20_061_318);
    }

    function _applyPatch() internal {
        vm.etch(address(FEED), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// A fresh copy of the PoC's attacker contract (UwuLend_First_exp), unchanged.
    function _attacker() internal returns (UwuLend_First_exp attacker) {
        address at = makeAddr("UwuLend_First attacker");
        deployCodeTo("UwuLend_First_exp.sol:UwuLend_First_exp", at);
        vm.allowCheatcodes(at); // its testExploit() calls vm.label
        attacker = UwuLend_First_exp(at);
    }

    function _reserves() internal view returns (uint256 weth, uint256 wbtc, uint256 dai) {
        weth = WETH.balanceOf(uWETH);
        wbtc = WBTC.balanceOf(uWBTC);
        dai = DAI.balanceOf(uDAI);
    }

    /// Control: on the original feed the same attack drains UwuLend's reserves.
    function test_vulnerable_selfLiquidationDrainsReserves() public {
        UwuLend_First_exp attacker = _attacker();
        (uint256 wethBefore, uint256 wbtcBefore, uint256 daiBefore) = _reserves();
        vm.pauseGasMetering(); // as an isolated call the nested flash-loan stack otherwise runs out of gas
        attacker.testExploit();
        vm.resumeGasMetering();
        (uint256 wethAfter, uint256 wbtcAfter, uint256 daiAfter) = _reserves();
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", WETH.balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("vulnerable: uWETH reserve lost", wethBefore - wethAfter, 18);
        emit log_named_decimal_uint("vulnerable: uWBTC reserve lost", wbtcBefore - wbtcAfter, 8);
        emit log_named_decimal_uint("vulnerable: uDAI reserve lost", daiBefore - daiAfter, 18);
        assertGt(WETH.balanceOf(address(attacker)), 800 ether, "vulnerable feed: attacker nets > 800 WETH");
        assertLt(wethAfter, wethBefore, "vulnerable feed: WETH reserve drained");
    }

    /// The patched feed: the same attack can no longer move the sUSDe price, the
    /// self-owned position never becomes liquidatable and the whole transaction reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        UwuLend_First_exp attacker = _attacker();
        (uint256 wethBefore, uint256 wbtcBefore, uint256 daiBefore) = _reserves();
        uint256 priceBefore = uwuPriceOracle.getAssetPrice(address(sUSDE));
        emit log_named_uint("patched: sUSDe price before", priceBefore);

        // The attack runs unchanged: the five Curve swaps no longer move the price, so the
        // self-owned position ends at health factor exactly 1.0 (LTV 90% = threshold), not
        // under water. The PoC's own bad-debt arithmetic (LTV x 110% bonus - 100%) then
        // underflows and the whole attack transaction reverts before any liquidation.
        vm.pauseGasMetering(); // as an isolated call the nested flash-loan stack otherwise runs out of gas
        vm.expectRevert(stdError.arithmeticError);
        attacker.testExploit();
        vm.resumeGasMetering();

        (uint256 wethAfter, uint256 wbtcAfter, uint256 daiAfter) = _reserves();
        emit log_named_decimal_uint("patched: attacker WETH", WETH.balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("patched: uWETH reserve", wethAfter, 18);
        assertEq(WETH.balanceOf(address(attacker)), 0, "attacker gains no WETH");
        assertEq(wethAfter, wethBefore, "uWETH reserve intact");
        assertEq(wbtcAfter, wbtcBefore, "uWBTC reserve intact");
        assertEq(daiAfter, daiBefore, "uDAI reserve intact");
    }

    /// The patched feed still prices sUSDe at the honest market value: the median of the
    /// 5 EMA legs + TWAP is within 0.05% of the original 11-entry median before the attack.
    function test_patched_priceMatchesUnmanipulatedMarket() public {
        uint256 original = uwuPriceOracle.getAssetPrice(address(sUSDE));
        _applyPatch();
        uint256 patched = uwuPriceOracle.getAssetPrice(address(sUSDE));
        emit log_named_uint("original sUSDe price", original);
        emit log_named_uint("patched sUSDe price ", patched);
        uint256 diff = patched > original ? patched - original : original - patched;
        assertLt(diff * 10_000, original * 5, "patched price within 0.05% of the original");
    }

    /// The attack's first step, replayed on its own: dump the same amounts of USDe into the
    /// five Curve pools. The original feed drops ~4%; the patched feed does not move.
    function test_patched_priceIgnoresCurveSpotSwaps() public {
        bytes memory originalCode = address(FEED).code;
        uint256 vulnBefore = uwuPriceOracle.getAssetPrice(address(sUSDE));
        _applyPatch();
        uint256 patchedBefore = uwuPriceOracle.getAssetPrice(address(sUSDE));
        vm.etch(address(FEED), originalCode);

        IERC20 USDE = IERC20(0x4c9EDD5852cd905f086C759E8383e09bff1E68B3);
        deal(address(USDE), address(this), 90_000_000 ether);
        _dump(USDE, 0xF55B0f6F2Da5ffDDb104b58a60F2862745960442, 0, 1, 8_730_453_498_050_216_501_648_556); // crvUSD
        _dump(USDE, 0xF36a4BA50C603204c3FC6d2dA8b78A7b69CBC67d, 0, 1, 14_477_791_691_163_726_567_797_192); // DAI
        _dump(USDE, 0x5dc1BF6f1e983C0b21EfB003c105133736fA0743, 1, 0, 46_652_158_056_743_271_680_044_538); // FRAX
        _dump(USDE, 0x670a72e6D22b0956C0D2573288F82DCc5d6E3a61, 1, 0, 4_925_427_200_616_322_077_942_681); // GHO
        _dump(USDE, 0x02950460E2b9529D0E00284A5fA2d7bDF3fA4d72, 0, 1, 14_886_912_832_938_992_141_787_347); // USDC

        uint256 vulnAfter = uwuPriceOracle.getAssetPrice(address(sUSDE));
        _applyPatch();
        uint256 patchedAfter = uwuPriceOracle.getAssetPrice(address(sUSDE));
        emit log_named_uint("original feed: before swaps", vulnBefore);
        emit log_named_uint("original feed: after swaps ", vulnAfter);
        emit log_named_uint("patched feed:  before swaps", patchedBefore);
        emit log_named_uint("patched feed:  after swaps ", patchedAfter);
        assertLt(vulnAfter * 100, vulnBefore * 97, "original feed drops more than 3%");
        assertEq(patchedAfter, patchedBefore, "patched feed unchanged by same-block swaps");
    }

    function _dump(IERC20 usde, address pool, int128 i, int128 j, uint256 amount) internal {
        usde.approve(pool, amount);
        ICurvePool(pool).exchange(i, j, amount, 0, address(this));
    }

    /// If the Uniswap TWAP reverts, the median falls back to the middle of the 5 EMA legs.
    function test_patched_twapFailureUsesEmaMedian() public {
        _applyPatch();
        vm.mockCallRevert(FEED.UNI_V3_TWAP_USDT_ORACLE(), abi.encodeWithSignature("getPrice()"), "");
        uint256[] memory emas = new uint256[](5);
        (emas[0],) = FEED.getUSDeFraxEMAInUSD();
        (emas[1],) = FEED.getUSDeUSDCEMAInUSD();
        (emas[2],) = FEED.getUSDeDAIEMAInUSD();
        (emas[3],) = FEED.getUSDeCrvUsdEMAInUSD();
        (emas[4],) = FEED.getUSDeGhoEMAInUSD();
        for (uint256 i = 0; i < 5; i++) {
            for (uint256 j = 0; j + 1 < 5 - i; j++) {
                if (emas[j] > emas[j + 1]) (emas[j], emas[j + 1]) = (emas[j + 1], emas[j]);
            }
        }
        uint256 expected = emas[2] * FEED.sUSDeScalingFactor() / 1e3;
        emit log_named_uint("patched price, TWAP down", FEED.getPrice());
        assertEq(FEED.getPrice(), expected, "median of the 5 EMA legs");
    }

    /// An honest user can still borrow and repay sUSDe against WETH, valued at the
    /// patched feed's price.
    function test_patched_borrowAndRepaySUSDe() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(address(WETH), alice, 10 ether);

        vm.startPrank(alice);
        WETH.approve(address(pool), type(uint256).max);
        pool.deposit(address(WETH), 10 ether, alice, 0);
        pool.borrow(address(sUSDE), 1000 ether, 2, 0, alice);
        assertEq(sUSDE.balanceOf(alice), 1000 ether, "alice received 1000 sUSDe");

        (, uint256 debtValue,,,, uint256 healthFactor) = pool.getUserAccountData(alice);
        uint256 price = uwuPriceOracle.getAssetPrice(address(sUSDE));
        emit log_named_decimal_uint("alice debt value", debtValue, 8);
        emit log_named_decimal_uint("alice health factor", healthFactor, 18);
        assertApproxEqAbs(debtValue, 1000 * price, 1, "debt valued at the patched sUSDe price");
        assertGt(healthFactor, 1e18, "position healthy");

        sUSDE.approve(address(pool), type(uint256).max);
        pool.repay(address(sUSDE), 1000 ether, 2, alice);
        vm.stopPrank();
        (, debtValue,,,,) = pool.getUserAccountData(alice);
        assertEq(debtValue, 0, "debt repaid");
    }
}
