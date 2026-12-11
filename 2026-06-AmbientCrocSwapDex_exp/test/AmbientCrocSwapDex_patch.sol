// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
import "./AmbientCrocSwapDex_exp.sol";

// Patch verification for the Ambient (CrocSwap) June 2026 exploit.
//
// The fix (patch/fix.diff): LevelBook.crossLevel() always flips the crossed tick's fee
// odometer (`feeOdometer_ = feeGlobal - feeOdometer_`). The vulnerable code skipped the
// flip when `feeGlobal == feeOdometer_`, i.e. when a freshly initialised tick above the
// price is crossed before any concentrated-liquidity fee has accrued. The tick then keeps
// `feeGlobal` instead of 0, the range's fee mileage drops by `feeGlobal` and wraps around
// (uint64), and harvest pays out a huge "reward".
//
// The patched runtime in patch/runtime/<address>.hex is patch/src/contracts/mixins/LevelBook.sol
// compiled into Ambient's HotProxy sidecar (the swap callpath) with the on-chain compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-06-AmbientCrocSwapDex_exp --match-path test/AmbientCrocSwapDex_patch.sol -vv

interface ICrocQueryFull {
    function queryCurveTick(address base, address quote, uint256 poolIdx) external view returns (int24);
    function queryRangeRewards(address owner, address base, address quote, uint256 poolIdx, int24 lowerTick,
        int24 upperTick) external view returns (uint128 liqRewards, uint128 baseRewards, uint128 quoteRewards);
}

contract AmbientCrocSwapDexPatchTest is Test {
    using AmbientTickMath for int24;

    address constant HOT_PROXY = 0xa9Dd587ad17Aed82CAc5596B16DCc9DeFEc885Cb;
    string constant PATCHED_RUNTIME = "patch/runtime/0xa9dd587ad17aed82cac5596b16dcc9defec885cb.hex";
    uint256 constant POOL_IDX = 420;
    // The fork state already has code at this test's first CREATE address, so deploy with CREATE2.
    bytes32 constant SALT = keccak256("ambient-patch");

    address profitReceiver;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_266_404);
        profitReceiver = makeAddr("profitReceiver");
        vm.label(CROC_SWAP_DEX, "Ambient CrocSwapDex");
        vm.label(HOT_PROXY, "Ambient HotProxy");
    }

    function _applyPatch() internal {
        vm.etch(HOT_PROXY, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _poolBalances() internal view returns (uint256 eth, uint256 usdc) {
        eth = CROC_SWAP_DEX.balance;
        usdc = IERC20(USDC_TOKEN).balanceOf(CROC_SWAP_DEX);
    }

    /// Control: on the original code the attack drains ~33.7 WETH + ~55.9k USDC.
    function test_vulnerable_exploitDrainsPool() public {
        (uint256 ethBefore, uint256 usdcBefore) = _poolBalances();
        AmbientCrocSwapDexAttacker exploit = new AmbientCrocSwapDexAttacker{salt: SALT}(profitReceiver);
        exploit.attack();
        (uint256 ethAfter, uint256 usdcAfter) = _poolBalances();

        uint256 wethProfit = IERC20(WETH_TOKEN).balanceOf(profitReceiver);
        uint256 usdcProfit = IERC20(USDC_TOKEN).balanceOf(profitReceiver);
        emit log_named_decimal_uint("vulnerable: WETH profit", wethProfit, 18);
        emit log_named_decimal_uint("vulnerable: USDC profit", usdcProfit, 6);
        emit log_named_decimal_uint("vulnerable: CrocSwapDex ETH lost", ethBefore - ethAfter, 18);
        emit log_named_decimal_uint("vulnerable: CrocSwapDex USDC lost", usdcBefore - usdcAfter, 6);
        assertGt(wethProfit, 30 ether, "vulnerable pool should lose WETH");
        assertGt(usdcProfit, 50_000e6, "vulnerable pool should lose USDC");
    }

    /// The same attack against the patched HotProxy: the harvest pays ~0, the attacker's native
    /// surplus comes back below the 50 ETH it borrowed, and repaying Balancer reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 ethBefore, uint256 usdcBefore) = _poolBalances();
        AmbientCrocSwapDexAttacker exploit = new AmbientCrocSwapDexAttacker{salt: SALT}(profitReceiver);

        // WETH9.transfer(BALANCER_VAULT, 50 ether) fails a bare require: empty revert data.
        vm.expectRevert(bytes(""));
        exploit.attack();

        (uint256 ethAfter, uint256 usdcAfter) = _poolBalances();
        emit log_named_decimal_uint("patched: CrocSwapDex ETH before", ethBefore, 18);
        emit log_named_decimal_uint("patched: CrocSwapDex ETH after", ethAfter, 18);
        emit log_named_decimal_uint("patched: CrocSwapDex USDC before", usdcBefore, 6);
        emit log_named_decimal_uint("patched: CrocSwapDex USDC after", usdcAfter, 6);
        assertEq(ethAfter, ethBefore, "pool ETH untouched");
        assertEq(usdcAfter, usdcBefore, "pool USDC untouched");
        assertEq(IERC20(WETH_TOKEN).balanceOf(profitReceiver), 0, "no WETH profit");
        assertEq(IERC20(USDC_TOKEN).balanceOf(profitReceiver), 0, "no USDC profit");
    }

    /// Honest flow through the patched swap path: an LP mints a range just above the price,
    /// a trader buys through it with real ETH, the LP harvests real fees and withdraws.
    function test_patched_swapAndLpFeesStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(alice, 1_000 ether);
        vm.deal(bob, 1_000 ether);

        int24 bidTick = _tick() + 3;
        int24 askTick = bidTick + 32;
        uint128 liq = 1024 * 1e12;

        // Alice mints a range above the price: at mint it holds only USDC (quote).
        deal(USDC_TOKEN, alice, 10_000e6);
        vm.prank(alice);
        IERC20(USDC_TOKEN).approve(CROC_SWAP_DEX, type(uint256).max);
        (int128 mintBase, int128 mintQuote) = _lp(alice, 0, 1, bidTick, askTick, liq);
        assertEq(mintBase, 0, "range above price needs no ETH");
        assertGt(mintQuote, 0, "mint pays USDC");

        // Bob buys through the whole range with real ETH (excess msg.value is refunded).
        uint256 bobEthBefore = bob.balance;
        (int128 swapBase, int128 swapQuote) = _buy(bob, 1_000 ether, askTick + 5);
        assertGt(swapBase, 0, "bob pays ETH");
        assertLt(swapQuote, 0, "bob receives USDC");
        assertEq(bobEthBefore - bob.balance, uint256(int256(swapBase)), "bob is charged exactly the swap's ETH");
        assertEq(IERC20(USDC_TOKEN).balanceOf(bob), uint256(int256(-swapQuote)), "bob receives the USDC");
        assertGt(_tick(), askTick, "price crossed the whole range");

        // Alice harvests: she earns fees from Bob's trade, a small fraction of its size.
        (int128 harvBase, int128 harvQuote) = _lp(alice, 0, 5, bidTick, askTick, 0);
        assertTrue(harvBase < 0 || harvQuote < 0, "harvest pays some fees");
        assertLt(uint256(int256(-harvQuote)), uint256(int256(-swapQuote)) / 100, "fees are a fraction of the trade");

        // After the JIT window Alice burns the range: Bob bought her USDC, so she gets ETH back.
        vm.warp(block.timestamp + 1 hours);
        (int128 burnBase, int128 burnQuote) = _lp(alice, 0, 2, bidTick, askTick, liq);
        assertLt(burnBase, 0, "burn returns ETH");
        assertEq(burnQuote, 0, "range is fully converted to ETH");

        emit log_named_decimal_int("mint: USDC paid", mintQuote, 6);
        emit log_named_decimal_int("swap: ETH paid", swapBase, 18);
        emit log_named_decimal_int("swap: USDC received", -swapQuote, 6);
        emit log_named_int("harvest: base flow (wei)", harvBase);
        emit log_named_decimal_int("harvest: USDC fees", -harvQuote, 6);
        emit log_named_decimal_int("burn: ETH returned", -burnBase, 18);
    }

    function _tick() internal view returns (int24) {
        return ICrocQueryFull(CROC_QUERY).queryCurveTick(address(0), USDC_TOKEN, POOL_IDX);
    }

    function _buy(address user, uint256 value, int24 limitTick) internal returns (int128, int128) {
        vm.prank(user);
        bytes memory out = ICrocSwapDex(CROC_SWAP_DEX).userCmd{value: value}(
            1, abi.encode(address(0), USDC_TOKEN, POOL_IDX, true, true, uint128(1e30), uint16(0),
                limitTick.getSqrtRatioAtTick(), uint128(0), uint8(0)));
        return abi.decode(out, (int128, int128));
    }

    function _lp(address user, uint256 value, uint8 code, int24 bidTick, int24 askTick, uint128 liq)
        internal returns (int128, int128) {
        vm.prank(user);
        bytes memory out = ICrocSwapDex(CROC_SWAP_DEX).userCmd{value: value}(
            2, abi.encode(code, address(0), USDC_TOKEN, POOL_IDX, bidTick, askTick, liq,
                AmbientTickMath.MIN_TICK.getSqrtRatioAtTick(), AmbientTickMath.MAX_TICK.getSqrtRatioAtTick() - 1,
                uint8(0), address(0)));
        return abi.decode(out, (int128, int128));
    }
}
