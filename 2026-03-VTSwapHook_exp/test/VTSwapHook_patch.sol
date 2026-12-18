// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
// The PoC's own attack contract, constants and V4 structs (VTSwapHookExploit, PoolKey, ...).
import "./VTSwapHook_exp.sol";

// Patch verification for the VTSwapHook (Arbitrum, March 2026) exact-output mispricing.
//
// The fix (patch/fix.diff): VTSwapHook._getUnspecifiedAmount() reverts unless
// amountSpecified < 0 (exact input). The hook's pricing helper and its own reserve
// update both treat |amountSpecified| as the amount paid IN, so an exact-output request
// was priced as if the caller were selling that many tokens of the other currency.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/...) compiled with the on-chain contract's exact compiler settings,
// immutables carried over; it is built by crypto-training's scripts/build-poc-patch.mjs
// and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-03-VTSwapHook_exp -vv

interface IPoolManagerClaims {
    function balanceOf(address owner, uint256 id) external view returns (uint256);
    function sync(address currency) external;
    function settle() external payable returns (uint256);
}

interface IVTSwapHookView {
    function reserve0() external view returns (uint256);
    function reserve1() external view returns (uint256);
    function getAmountOutTforVT(uint256 amountT) external view returns (uint256);
    function getAmountOutVTforT(uint256 amountVT) external view returns (uint256);
}

/// An honest swapper: one exact-input swap per unlock, paying the input and taking the output.
contract HonestSwapper {
    IUniswapV4PoolManager private constant manager = IUniswapV4PoolManager(POOL_MANAGER);

    bool private zeroForOne;
    uint256 private amountIn;

    function swapExactIn(bool _zeroForOne, uint256 _amountIn) external returns (uint256 amountOut) {
        zeroForOne = _zeroForOne;
        amountIn = _amountIn;
        address tokenOut = _zeroForOne ? ATH : VATH;
        uint256 before = IERC20(tokenOut).balanceOf(address(this));
        manager.unlock("");
        amountOut = IERC20(tokenOut).balanceOf(address(this)) - before;
    }

    function unlockCallback(bytes calldata) external returns (bytes memory) {
        require(msg.sender == POOL_MANAGER, "only PoolManager");
        int256 packed = manager.swap(
            PoolKey({currency0: VATH, currency1: ATH, fee: 0, tickSpacing: 1, hooks: VTSWAP_HOOK}),
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? V4_MIN_USABLE_SQRT_PRICE : V4_MAX_USABLE_SQRT_PRICE
            }),
            ""
        );
        int128 d0 = int128(packed >> 128);
        int128 d1 = int128(packed);
        (address tokenIn, address tokenOut, int128 dIn, int128 dOut) =
            zeroForOne ? (VATH, ATH, d0, d1) : (ATH, VATH, d1, d0);
        require(uint256(uint128(-dIn)) == amountIn, "input delta");
        // pay the input
        IPoolManagerClaims(POOL_MANAGER).sync(tokenIn);
        IERC20(tokenIn).transfer(POOL_MANAGER, amountIn);
        IPoolManagerClaims(POOL_MANAGER).settle();
        // take the output
        manager.take(tokenOut, address(this), uint256(uint128(dOut)));
        return "";
    }
}

contract VTSwapHookPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xbf4b4a83708474528a93c123f817e7f2a0637a88.hex";
    IVTSwapHookView constant HOOK = IVTSwapHookView(VTSWAP_HOOK);
    IPoolManagerClaims constant PM = IPoolManagerClaims(POOL_MANAGER);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8547", 446_382_719);
        vm.label(VTSWAP_HOOK, "VTSwapHook");
        vm.label(POOL_MANAGER, "Uniswap V4 PoolManager");
        vm.label(VATH, "vATH");
        vm.label(ATH, "ATH");
    }

    function _applyPatch() internal {
        vm.etch(VTSWAP_HOOK, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The hook's liquidity is held as PoolManager ERC-6909 claims (id = currency address).
    function _hookClaims() internal view returns (uint256 vath, uint256 ath) {
        vath = PM.balanceOf(VTSWAP_HOOK, uint256(uint160(VATH)));
        ath = PM.balanceOf(VTSWAP_HOOK, uint256(uint160(ATH)));
    }

    /// Control: on the original hook the same exploit takes vATH and ATH for free.
    function test_vulnerable_roundTripDrainsHook() public {
        (uint256 vathBefore, uint256 athBefore) = _hookClaims();
        VTSwapHookExploit exploit = new VTSwapHookExploit(ATTACKER);
        exploit.execute();
        uint256 vathProfit = IERC20(VATH).balanceOf(ATTACKER);
        uint256 athProfit = IERC20(ATH).balanceOf(ATTACKER);
        (uint256 vathAfter, uint256 athAfter) = _hookClaims();
        emit log_named_decimal_uint("vulnerable: attacker vATH", vathProfit, 18);
        emit log_named_decimal_uint("vulnerable: attacker ATH", athProfit, 18);
        emit log_named_decimal_uint("vulnerable: hook vATH claims lost", vathBefore - vathAfter, 18);
        emit log_named_decimal_uint("vulnerable: hook ATH claims lost", athBefore - athAfter, 18);
        assertGt(vathProfit, 1_000_000e18, "vATH drained");
        assertGt(athProfit, 900_000e18, "ATH drained");
        assertEq(vathBefore - vathAfter, vathProfit, "vATH came out of the hook");
        assertEq(athBefore - athAfter, athProfit, "ATH came out of the hook");
    }

    /// Same exploit, patched hook: the exact-output leg reverts and the whole unlock is rolled back.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 vathBefore, uint256 athBefore) = _hookClaims();
        uint256 r0 = HOOK.reserve0();
        uint256 r1 = HOOK.reserve1();
        uint256 attackerVath = IERC20(VATH).balanceOf(ATTACKER);
        uint256 attackerAth = IERC20(ATH).balanceOf(ATTACKER);

        VTSwapHookExploit exploit = new VTSwapHookExploit(ATTACKER);
        // V4 wraps a hook revert: WrappedError(hook, beforeSwap.selector, reason, HookCallFailed()).
        vm.expectRevert(
            abi.encodeWithSignature(
                "WrappedError(address,bytes4,bytes,bytes)",
                VTSWAP_HOOK,
                bytes4(0x575e24b4), // IHooks.beforeSwap
                abi.encodeWithSignature("Error(string)", "Exact output not supported"),
                abi.encodeWithSignature("HookCallFailed()")
            )
        );
        exploit.execute();

        (uint256 vathAfter, uint256 athAfter) = _hookClaims();
        assertEq(vathAfter, vathBefore, "hook keeps its vATH");
        assertEq(athAfter, athBefore, "hook keeps its ATH");
        assertEq(HOOK.reserve0(), r0, "reserve0 unchanged");
        assertEq(HOOK.reserve1(), r1, "reserve1 unchanged");
        assertEq(IERC20(VATH).balanceOf(ATTACKER), attackerVath, "no vATH for the attacker");
        assertEq(IERC20(ATH).balanceOf(ATTACKER), attackerAth, "no ATH for the attacker");
        emit log_named_decimal_uint("patched: hook vATH claims", vathAfter, 18);
        emit log_named_decimal_uint("patched: hook ATH claims", athAfter, 18);
    }

    /// The patched hook still serves exact-input swaps in both directions at the quoted price,
    /// books reserves as before, and an exact-input round trip loses the fee instead of profiting.
    function test_patched_exactInputSwapsStillWork() public {
        _applyPatch();
        HonestSwapper user = new HonestSwapper();
        uint256 athIn = 10_000e18;
        deal(ATH, address(user), athIn);

        // T -> VT (ATH in, vATH out): VT is currency0, so zeroForOne = false.
        uint256 quoteVt = HOOK.getAmountOutTforVT(athIn);
        uint256 r0 = HOOK.reserve0();
        uint256 r1 = HOOK.reserve1();
        uint256 vathOut = user.swapExactIn(false, athIn);
        assertEq(vathOut, quoteVt, "vATH out matches the hook's own quote");
        assertEq(HOOK.reserve0(), r0 - vathOut, "VT reserve debited by the output");
        assertEq(HOOK.reserve1(), r1 + athIn, "T reserve credited with the full input");

        // VT -> T (vATH in, ATH out): swap everything back.
        uint256 quoteT = HOOK.getAmountOutVTforT(vathOut);
        uint256 athBack = user.swapExactIn(true, vathOut);
        assertEq(athBack, quoteT, "ATH out matches the hook's own quote");
        assertLt(athBack, athIn, "an exact-input round trip pays the fee, no free tokens");
        assertEq(IERC20(VATH).balanceOf(address(user)), 0, "all vATH swapped back");
        emit log_named_decimal_uint("honest: ATH in", athIn, 18);
        emit log_named_decimal_uint("honest: vATH out", vathOut, 18);
        emit log_named_decimal_uint("honest: ATH back", athBack, 18);
    }
}
