// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {GoldPesaExploiter, IERC20, IPoolManager, PoolKey, SwapParams} from "./GoldPesa_exp.sol";

// Patch verification for the GoldPesa GPXHooks shared-unlock exploit (Base, Oct 2026).
//
// The fix (patch/fix.diff): reBalance() reads the PositionManager's GPX and USDC deltas in the
// current PoolManager unlock (exttload) and reverts with PositionManagerDeltaNotSettled() if either
// is non-zero, before BURN_POSITION + TAKE_PAIR. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the on-chain
// contract's exact compiler settings (bytecode reproduced), immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-10-GoldPesa_exp -vv

interface IGPXHooks {
    function positionId() external view returns (uint256);
    function lastRebalance() external view returns (uint256);
    function lowerTick() external view returns (int24);
    function beforeSwap(address, PoolKey calldata, SwapParams calldata, bytes calldata)
        external
        returns (bytes4, int256, uint24);
}

/// An honest GPX buyer: one exact-input USDC -> GPX swap in its own unlock, fully settled.
contract HonestBuyer {
    IPoolManager constant PM = IPoolManager(0x498581fF718922c3f8e6A244956aF099B2652b2b);
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant GPX = 0x454F8c3f1FC79a98363DB6104A20AC59A02A3133;
    address constant HOOK = 0x4519e2b040ff1B64fa03aBe2AeF0BC99D7CcEaA8;
    uint160 constant MAX_SQRT_PRICE = 1461446703485210103287273052203988822378723970342;

    function buy(uint256 usdcIn) external {
        PM.unlock(abi.encode(usdcIn));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(PM), "only pm");
        uint256 usdcIn = abi.decode(data, (uint256));
        PoolKey memory key = PoolKey({currency0: GPX, currency1: USDC, fee: 0, tickSpacing: 1, hooks: HOOK});
        int256 d = PM.swap(
            key, SwapParams({zeroForOne: false, amountSpecified: -int256(usdcIn), sqrtPriceLimitX96: MAX_SQRT_PRICE - 1}), ""
        );
        int128 a0 = int128(d >> 128); // GPX received
        int128 a1 = int128(d); // USDC owed
        PM.sync(USDC);
        IERC20(USDC).transfer(address(PM), uint256(uint128(-a1)));
        PM.settle();
        PM.take(GPX, address(this), uint256(uint128(a0)));
        return "";
    }
}

contract GoldPesaPatchTest is Test {
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant GPX = 0x454F8c3f1FC79a98363DB6104A20AC59A02A3133;
    address constant PM = 0x498581fF718922c3f8e6A244956aF099B2652b2b;
    address constant HOOK = 0x4519e2b040ff1B64fa03aBe2AeF0BC99D7CcEaA8;
    IGPXHooks constant hooks = IGPXHooks(HOOK);
    string constant PATCHED_RUNTIME = "patch/runtime/0x4519e2b040ff1b64fa03abe2aef0bc99d7cceaa8.hex";

    // v4-core errors the PoolManager uses to wrap a reverting hook call
    error WrappedError(address target, bytes4 selector, bytes reason, bytes details);
    error HookCallFailed();
    // the patched GPXHooks error
    error PositionManagerDeltaNotSettled();

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", 52078501);
        vm.warp(1790946351); // attack block timestamp: the hourly rebalance is due
        vm.label(HOOK, "GPXHooks");
        vm.label(PM, "PoolManager");
    }

    function _applyPatch() internal {
        vm.etch(HOOK, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original hook the same attack pulls 114,999.999186 USDC out of the PoolManager.
    function test_vulnerable_exploitStealsUSDC() public {
        uint256 pmBefore = IERC20(USDC).balanceOf(PM);
        GoldPesaExploiter exploiter = new GoldPesaExploiter();
        exploiter.attack();
        uint256 profit = IERC20(USDC).balanceOf(address(exploiter));
        emit log_named_decimal_uint("vulnerable: USDC stolen via own-position burn", exploiter.stolenUSDC(), 6);
        emit log_named_decimal_uint("vulnerable: attacker net USDC", profit, 6);
        emit log_named_decimal_uint("vulnerable: PoolManager USDC lost", pmBefore - IERC20(USDC).balanceOf(PM), 6);
        assertApproxEqRel(exploiter.stolenUSDC(), 114_999_999186, 1e14);
        assertGt(profit, 100_000e6, "vulnerable hook is drained");
    }

    /// Patched: the same attack reverts at the hook's delta check; nothing leaves the PoolManager.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pmBefore = IERC20(USDC).balanceOf(PM);
        uint256 posBefore = hooks.positionId();
        uint256 lastBefore = hooks.lastRebalance();

        GoldPesaExploiter exploiter = new GoldPesaExploiter();
        vm.expectRevert(
            abi.encodeWithSelector(
                WrappedError.selector,
                HOOK,
                IGPXHooks.beforeSwap.selector,
                abi.encodeWithSelector(PositionManagerDeltaNotSettled.selector),
                abi.encodeWithSelector(HookCallFailed.selector)
            )
        );
        exploiter.attack();

        emit log_named_decimal_uint("patched: PoolManager USDC before", pmBefore, 6);
        emit log_named_decimal_uint("patched: PoolManager USDC after", IERC20(USDC).balanceOf(PM), 6);
        emit log_named_decimal_uint("patched: attacker USDC", IERC20(USDC).balanceOf(address(exploiter)), 6);
        assertEq(IERC20(USDC).balanceOf(PM), pmBefore, "PoolManager keeps its USDC");
        assertEq(IERC20(USDC).balanceOf(address(exploiter)), 0, "attacker gets nothing");
        assertEq(hooks.positionId(), posBefore, "protocol position not burned");
        assertEq(hooks.lastRebalance(), lastBefore, "no rebalance happened");
    }

    /// Patched: honest swaps still trigger the hourly rebalance, and the hook re-mints with the full
    /// USDC of the burned position (no netting against anyone's debt).
    function test_patched_honestSwapsStillRebalance() public {
        _applyPatch();
        HonestBuyer buyer = new HonestBuyer();
        deal(USDC, address(buyer), 11_000e6);
        uint256 posBefore = hooks.positionId();
        int24 tickBefore = hooks.lowerTick();

        buyer.buy(5_500e6); // same pump as the attack: no rebalance yet
        assertEq(hooks.positionId(), posBefore, "first buy does not rebalance");

        vm.recordLogs();
        buyer.buy(5_500e6); // second buy: beforeSwap rebalances
        Vm.Log[] memory logs = vm.getRecordedLogs();

        bytes32 rebalanced = keccak256("Rebalanced(uint256,int24,int24,uint256,uint256,uint256,uint256,uint256)");
        uint256 usdcDeposited;
        bool found;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == HOOK && logs[i].topics[0] == rebalanced) {
                (,,, usdcDeposited,,,) =
                    abi.decode(logs[i].data, (int24, int24, uint256, uint256, uint256, uint256, uint256));
                found = true;
            }
        }
        emit log_named_decimal_uint("patched: USDC re-deposited by the honest rebalance", usdcDeposited, 6);
        emit log_named_uint("patched: new protocol position id", hooks.positionId());
        assertTrue(found, "Rebalanced emitted");
        assertEq(hooks.lastRebalance(), block.timestamp, "rebalanced now");
        assertTrue(hooks.positionId() != posBefore, "protocol position re-minted");
        assertEq(hooks.lowerTick(), tickBefore + 1, "floor moved up one tick");
        // the attack left the hook only 33,868.6 USDC to re-deposit; honestly it gets the whole burn
        assertGt(usdcDeposited, 140_000e6, "full burn credit re-deposited");
        assertGt(IERC20(GPX).balanceOf(address(buyer)), 0, "buyer received GPX");
    }
}
