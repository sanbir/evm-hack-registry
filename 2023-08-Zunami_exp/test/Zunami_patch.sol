// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./2023-08-Zunami.sol"; // ZunamiUZDDrain: the attack, as the EVM Playground runs it

// Patch verification for the Zunami UZD exploit (Aug 2023).
//
// The fix (patch/fix.diff): MIMCurveStakeDao.totalHoldings() stops pricing its SDT, CRV and
// SPELL rewards (`claimable_reward + balanceOf`, a donatable balance) through a SushiSwap
// getAmountsOut() spot quote. It reports the Curve LP position plus the stablecoins it holds;
// rewards count once autoCompound() has sold them and deposited the proceeds.
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the on-chain
// contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2023-08-Zunami_exp --match-path test/Zunami_patch.sol -vv

interface IUZDPriced is IERC20 {
    function cacheAssetPrice() external;
    function assetPrice() external view returns (uint256);
    function assetPriceCached() external view returns (uint256);
}

interface IStrategyHoldings {
    function totalHoldings() external view returns (uint256);
}

interface IUniV2Router {
    function swapExactTokensForTokens(uint256, uint256, address[] calldata, address, uint256)
        external
        returns (uint256[] memory);
}

contract ZunamiPatchTest is Test {
    IUZDPriced constant UZD_ = IUZDPriced(0xb40b6608B2743E691C9B54DdBDEe7bf03cd79f1c);
    address constant STRATEGY = 0x9848EDb097Bee96459dFf7609fb582b80A8F8EfD; // MIMCurveStakeDao
    IERC20 constant WETH_ = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IERC20 constant USDT_ = IERC20(0xdAC17F958D2ee523a2206206994597C13D831ec7);
    IERC20 constant USDC_ = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IERC20 constant SDT_ = IERC20(0x73968b9a57c6E53d41345FD57a6E6ae27d6CDB2F);
    address constant MIM = 0x99D8a9C45b2ecA8864373A26D1459e3Dff1e17F3; // the strategy's extra `token`
    IERC20 constant crvFRAX_ = IERC20(0x3175Df0976dFA876431C2E9eE6Bc45b65d3473CC);
    IERC20 constant crvUSD_ = IERC20(0xf939E0A03FB07F59A73314E73794Be0E57ac1b4E);
    address constant UZD_crvFRAX_POOL_ = 0x68934F60758243eafAf4D2cFeD27BF8010bede3a;
    address constant crvUSD_UZD_POOL_ = 0xfC636D819d1a98433402eC9dEC633d864014F28C;
    ICurve constant ETH_SDT_POOL_ = ICurve(0xfB8814D005C5f32874391e888da6eB2fE7a27902);
    IUniV2Router constant SUSHI = IUniV2Router(0xd9e1cE17f2641f24aE83637ab66a2cca9C378B9F);

    // anvil_state.json stores this Curve v2 pool's code with one spurious trailing zero byte
    // (22653 bytes instead of the live 22652). The Vyper pool reads its immutables relative to
    // CODESIZE, so on the raw dump coins() come out shifted and the original PoC
    // (test/Zunami_exp.sol) reverts deep inside lpPrice(). The EVM Playground replays this PoC with
    // the live code (its `codeOverrides`); setUp() applies the same correction by dropping that byte.
    address constant DUMPED_CURVE_POOL = 0xB576491F1E6e5E62f1d8F26062Ee822B40B0E0d4;

    string constant PATCHED_RUNTIME = "patch/runtime/0x9848edb097bee96459dff7609fb582b80a8f8efd.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 17_908_949);
        bytes memory code = DUMPED_CURVE_POOL.code;
        require(code.length == 22_653 && code[code.length - 1] == 0x00, "unexpected dumped pool code");
        assembly {
            mstore(code, sub(mload(code), 1))
        }
        vm.etch(DUMPED_CURVE_POOL, code);
        vm.label(address(UZD_), "UZD");
        vm.label(STRATEGY, "MIMCurveStakeDao");
    }

    function _applyPatch() internal {
        vm.etch(STRATEGY, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _poolsUZD() internal view returns (uint256) {
        return UZD_.balanceOf(UZD_crvFRAX_POOL_) + UZD_.balanceOf(crvUSD_UZD_POOL_);
    }

    /// Control: on the original code the attack inflates lpPrice and drains the Curve UZD pools.
    function test_vulnerable_exploitInflatesUZDAndDrainsPools() public {
        uint256 priceBefore = UZD_.assetPriceCached();
        uint256 frax0 = crvFRAX_.balanceOf(UZD_crvFRAX_POOL_);
        uint256 crvusd0 = crvUSD_.balanceOf(crvUSD_UZD_POOL_);

        ZunamiUZDDrain attacker = new ZunamiUZDDrain();
        attacker.testExploit();

        uint256 priceAfter = UZD_.assetPriceCached();
        emit log_named_decimal_uint("vulnerable: UZD cached price before", priceBefore, 18);
        emit log_named_decimal_uint("vulnerable: UZD cached price after", priceAfter, 18);
        emit log_named_decimal_uint("vulnerable: attacker WETH", WETH_.balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("vulnerable: attacker USDT", USDT_.balanceOf(address(attacker)), 6);
        emit log_named_decimal_uint(
            "vulnerable: crvFRAX taken from UZD/crvFRAX pool", frax0 - crvFRAX_.balanceOf(UZD_crvFRAX_POOL_), 18
        );
        emit log_named_decimal_uint(
            "vulnerable: crvUSD taken from crvUSD/UZD pool", crvusd0 - crvUSD_.balanceOf(crvUSD_UZD_POOL_), 18
        );
        assertGt(priceAfter, priceBefore * 3, "lpPrice ratcheted up more than 3x");
        assertEq(WETH_.balanceOf(address(attacker)), 1_152_913_811_977_198_057_525, "attacker keeps ~1,152.91 WETH");
    }

    /// The patched strategy: the same attack (same contract, same calls, same fork block) cannot
    /// repay its flash loans, so the whole transaction reverts and the Curve UZD pools keep their funds.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 priceBefore = UZD_.assetPriceCached();
        uint256 frax0 = crvFRAX_.balanceOf(UZD_crvFRAX_POOL_);
        uint256 crvusd0 = crvUSD_.balanceOf(crvUSD_UZD_POOL_);

        ZunamiUZDDrain attacker = new ZunamiUZDDrain();
        vm.expectRevert();
        attacker.testExploit();

        emit log_named_decimal_uint("patched: UZD cached price", UZD_.assetPriceCached(), 18);
        emit log_named_decimal_uint("patched: attacker WETH", WETH_.balanceOf(address(attacker)), 18);
        assertEq(UZD_.assetPriceCached(), priceBefore, "lpPrice unchanged");
        assertEq(WETH_.balanceOf(address(attacker)), 0, "no WETH profit");
        assertEq(USDT_.balanceOf(address(attacker)), 0, "no USDT profit");
        assertEq(crvFRAX_.balanceOf(UZD_crvFRAX_POOL_), frax0, "UZD/crvFRAX pool keeps its crvFRAX");
        assertEq(crvUSD_.balanceOf(crvUSD_UZD_POOL_), crvusd0, "crvUSD/UZD pool keeps its crvUSD");
    }

    /// The attack's core step on the patched code, without the flash loans: donate SDT to the strategy,
    /// skew the Sushi SDT/WETH pool, then rebase. The strategy's totalHoldings() does not move, and
    /// lpPrice stays where it was (the original code reports ~12.6M USD here and lpPrice jumps 3.47x).
    function test_patched_donationAndSpotSkewDoNotMovePrice() public {
        _applyPatch();
        uint256 holdingsBefore = IStrategyHoldings(STRATEGY).totalHoldings();
        uint256 livePriceBefore = UZD_.assetPrice();

        deal(address(WETH_), address(this), 10_011 ether);
        WETH_.approve(address(ETH_SDT_POOL_), type(uint256).max);
        WETH_.approve(address(SUSHI), type(uint256).max);
        ETH_SDT_POOL_.exchange(0, 1, 11 ether, 0, false, address(this));
        uint256 donated = SDT_.balanceOf(address(this));
        SDT_.transfer(STRATEGY, donated);
        address[] memory path = new address[](2);
        path[0] = address(WETH_);
        path[1] = address(SDT_);
        SUSHI.swapExactTokensForTokens(10_000 ether, 0, path, address(this), block.timestamp);
        UZD_.cacheAssetPrice();

        uint256 holdingsAfter = IStrategyHoldings(STRATEGY).totalHoldings();
        emit log_named_decimal_uint("patched: SDT donated to the strategy", donated, 18);
        emit log_named_decimal_uint("patched: strategy totalHoldings before (USD)", holdingsBefore, 18);
        emit log_named_decimal_uint("patched: strategy totalHoldings after (USD)", holdingsAfter, 18);
        emit log_named_decimal_uint("patched: UZD live price before", livePriceBefore, 18);
        emit log_named_decimal_uint("patched: UZD live price after", UZD_.assetPrice(), 18);
        emit log_named_decimal_uint("patched: UZD cached price after cacheAssetPrice()", UZD_.assetPriceCached(), 18);
        assertGt(donated, 50_000 ether, "donation happened");
        assertEq(holdingsAfter, holdingsBefore, "donation + skew add no value to the strategy");
        assertApproxEqRel(UZD_.assetPrice(), livePriceBefore, 0.0001e18, "lpPrice moves < 0.01%");
        assertLt(UZD_.assetPriceCached(), 0.92e18, "no rebase jump");
    }

    /// Functionality: the patched totalHoldings() still counts the assets the strategy really holds.
    /// With 100,000 USDC and 50,000 MIM in the strategy (and no rewards), the patched code reports
    /// exactly what the original code reports: 150,000 USD.
    function test_patched_holdingsStillCountRealAssets() public {
        deal(address(USDC_), STRATEGY, 100_000e6);
        deal(MIM, STRATEGY, 50_000 ether);
        uint256 holdingsOriginal = IStrategyHoldings(STRATEGY).totalHoldings();
        _applyPatch();
        uint256 holdingsPatched = IStrategyHoldings(STRATEGY).totalHoldings();

        emit log_named_decimal_uint("original totalHoldings with 100k USDC + 50k MIM (USD)", holdingsOriginal, 18);
        emit log_named_decimal_uint("patched totalHoldings with 100k USDC + 50k MIM (USD)", holdingsPatched, 18);
        assertEq(holdingsPatched, 150_000e18, "stablecoins and MIM count 1:1");
        assertEq(holdingsPatched, holdingsOriginal, "same value as the original code when no rewards are priced");
    }

    /// Functionality: an honest user can still buy UZD on Curve and sell it back on the patched code
    /// (every UZD transfer re-reads lpPrice, i.e. the patched totalHoldings()).
    function test_patched_honestUZDRoundTripWorks() public {
        _applyPatch();
        address user = makeAddr("user");
        deal(address(crvUSD_), user, 100_000 ether);
        vm.startPrank(user);
        crvUSD_.approve(crvUSD_UZD_POOL_, type(uint256).max);
        UZD_.approve(crvUSD_UZD_POOL_, type(uint256).max);
        ICurvePool(crvUSD_UZD_POOL_).exchange(1, 0, 100_000 ether, 0, user); // crvUSD -> UZD
        uint256 uzd = UZD_.balanceOf(user);
        ICurvePool(crvUSD_UZD_POOL_).exchange(0, 1, uzd, 0, user); // UZD -> crvUSD
        vm.stopPrank();

        emit log_named_decimal_uint("patched: UZD bought for 100,000 crvUSD", uzd, 18);
        emit log_named_decimal_uint("patched: crvUSD back after selling it", crvUSD_.balanceOf(user), 18);
        assertGt(uzd, 0, "bought UZD");
        assertEq(UZD_.balanceOf(user), 0, "sold all UZD");
        assertGt(crvUSD_.balanceOf(user), 99_000 ether, "round trip loses only pool fees");
    }
}
