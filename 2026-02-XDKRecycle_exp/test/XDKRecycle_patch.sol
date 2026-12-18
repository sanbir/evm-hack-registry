// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./XDKRecycle_exp.sol";

// Patch verification for the XDK (Feb 2026) sell-side "recycle".
//
// The fix (patch/fix.diff): _recycleFromBlackHoleOnSell() no longer moves XDK out of the
// live XDK/GPC pair (two super._transfer(uniswapV2Pair, ...) calls) and no longer calls
// lpContract.sync(). The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/contracts/XDK.sol) compiled with the on-chain contract's exact
// compiler settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// The attack is the PoC's own XDKRecycleAttack (imported from test/XDKRecycle_exp.sol),
// deployed and called exactly as testExploit() does.
//
// Run offline: _shared/run_poc.sh 2026-02-XDKRecycle_exp --match-path test/XDKRecycle_patch.sol -vv

interface IXDKView is IERC20 {
    function thisRecycleBalance() external view returns (uint256);
    function thisRecycleMaxBalance() external view returns (uint256);
}

contract XDKRecyclePatchTest is Test {
    uint256 constant FORK_BLOCK = 81_556_795;
    string constant PATCHED_RUNTIME = "patch/runtime/0x02739be625f7a1cb196f42dceee630c394dd9faa.hex";
    bytes4 constant ERC20_INSUFFICIENT_BALANCE = bytes4(keccak256("ERC20InsufficientBalance(address,uint256,uint256)"));

    IPancakePair constant pair = IPancakePair(XDK_GPC_PAIR);
    IPancakeRouter constant router = IPancakeRouter(payable(PANCAKE_ROUTER));

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", FORK_BLOCK);
        vm.label(XDK, "XDK");
        vm.label(GPC, "GPC");
        vm.label(XDK_GPC_PAIR, "Pancake XDK/GPC Pair");
        vm.label(WBNB_GPC_PAIR, "Pancake WBNB/GPC Pair");
    }

    function _applyPatch() internal {
        vm.etch(XDK, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Deploys the attack from the real attacker EOA, as testExploit() does. anvil_state.json
    /// already has code at the attacker's next CREATE address (0xcf3C...6F8b), so a plain `new`
    /// hits CreateCollision (testExploit() itself fails that way now); CREATE2 with a fixed salt
    /// deploys the same bytecode at a fresh address.
    function _deployAttack() internal returns (XDKRecycleAttack attack) {
        vm.startPrank(ATTACKER);
        attack = new XDKRecycleAttack{salt: keccak256("XDKRecycle_patch")}(ATTACKER);
        vm.stopPrank();
    }

    function _reserves() internal view returns (uint256 rXdk, uint256 rGpc) {
        (uint112 r0, uint112 r1,) = pair.getReserves(); // token0 = XDK, token1 = GPC
        (rXdk, rGpc) = (r0, r1);
    }

    /// Control: on the original code the attack drains GPC from the XDK/GPC pair and nets > 6 WBNB.
    function test_vulnerable_exploitDrainsPool() public {
        uint256 wbnbBefore = IERC20(WBNB_TOKEN).balanceOf(ATTACKER);
        (, uint256 gpcBefore) = _reserves();

        XDKRecycleAttack attack = _deployAttack();
        vm.prank(ATTACKER);
        attack.attack();

        uint256 profit = IERC20(WBNB_TOKEN).balanceOf(ATTACKER) - wbnbBefore;
        (, uint256 gpcAfter) = _reserves();
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair GPC reserve before", gpcBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair GPC reserve after", gpcAfter, 18);
        assertGt(profit, 6 ether, "vulnerable XDK should be exploitable");
        assertLt(gpcAfter, gpcBefore, "the pair should lose GPC");
    }

    /// Patched: the same attack cannot repay its flash swap; everything unwinds.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 wbnbBefore = IERC20(WBNB_TOKEN).balanceOf(ATTACKER);
        (uint256 xdkBefore, uint256 gpcBefore) = _reserves();
        uint256 pairXdkBalBefore = IERC20(XDK).balanceOf(XDK_GPC_PAIR);
        uint256 pairGpcBalBefore = IERC20(GPC).balanceOf(XDK_GPC_PAIR);

        XDKRecycleAttack attack = _deployAttack();
        // The attack still runs end to end inside pancakeCall, but without the recycle it ends
        // holding 95,129,986.06 GPC against a 100,039,377.22 GPC flash-swap repayment.
        vm.prank(ATTACKER);
        vm.expectRevert(
            abi.encodeWithSelector(
                ERC20_INSUFFICIENT_BALANCE,
                address(attack),
                uint256(95_129_986_063_611_564_354_235_857),
                uint256(100_039_377_221_674_607_310_669_312)
            )
        );
        attack.attack();

        (uint256 xdkAfter, uint256 gpcAfter) = _reserves();
        emit log_named_decimal_uint("patched: attacker WBNB before", wbnbBefore, 18);
        emit log_named_decimal_uint("patched: attacker WBNB after", IERC20(WBNB_TOKEN).balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: pair GPC reserve after", gpcAfter, 18);
        assertEq(IERC20(WBNB_TOKEN).balanceOf(ATTACKER), wbnbBefore, "attacker must not profit");
        assertEq(xdkAfter, xdkBefore, "XDK reserve unchanged");
        assertEq(gpcAfter, gpcBefore, "GPC reserve unchanged");
        assertEq(IERC20(XDK).balanceOf(XDK_GPC_PAIR), pairXdkBalBefore, "pair keeps its XDK");
        assertEq(IERC20(GPC).balanceOf(XDK_GPC_PAIR), pairGpcBalBefore, "pair keeps its GPC");
    }

    function _swap(address user, address tokenIn, address tokenOut, uint256 amountIn) internal returns (uint256 got) {
        address[] memory path = new address[](2);
        path[0] = tokenIn;
        path[1] = tokenOut;
        uint256 before = IERC20(tokenOut).balanceOf(user);
        vm.startPrank(user);
        IERC20(tokenIn).approve(PANCAKE_ROUTER, amountIn);
        router.swapExactTokensForTokensSupportingFeeOnTransferTokens(amountIn, 0, path, user, block.timestamp);
        vm.stopPrank();
        got = IERC20(tokenOut).balanceOf(user) - before;
    }

    /// The patch keeps XDK tradeable: an honest user buys and sells through the router, the
    /// sell runs the recycle hook's accounting, and the pair's k never drops.
    function test_patched_honestBuyAndSellStillWork() public {
        _applyPatch();
        address user = makeAddr("user");
        deal(WBNB_TOKEN, user, 1 ether);

        uint256 gpcIn = _swap(user, WBNB_TOKEN, GPC, 1 ether);
        uint256 xdkBought = _swap(user, GPC, XDK, gpcIn);
        assertGt(xdkBought, 0, "buy works");

        // First sell: the recycle window is stale at the fork block, so this sell only resets it.
        uint256 gpcOut1 = _swap(user, XDK, GPC, xdkBought / 4);
        assertGt(gpcOut1, 0, "first sell pays GPC");

        // Second sell: the recycle body runs (thisRecycleBalance grows) but the pair's k may not drop.
        uint256 recycledBefore = IXDKView(XDK).thisRecycleBalance();
        (uint256 rx0, uint256 rg0) = _reserves();
        uint256 gpcOut2 = _swap(user, XDK, GPC, xdkBought / 4);
        (uint256 rx1, uint256 rg1) = _reserves();

        emit log_named_decimal_uint("patched: XDK bought", xdkBought, 18);
        emit log_named_decimal_uint("patched: GPC from 2nd sell", gpcOut2, 18);
        emit log_named_uint("patched: k before 2nd sell (1e36)", (rx0 * rg0) / 1e36);
        emit log_named_uint("patched: k after 2nd sell (1e36)", (rx1 * rg1) / 1e36);
        assertGt(gpcOut2, 0, "second sell pays GPC");
        assertGt(IXDKView(XDK).thisRecycleBalance(), recycledBefore, "recycle hook ran");
        assertGe(rx1 * rg1, rx0 * rg0, "no reserve is removed outside swap/mint: k does not drop");
        assertEq(IERC20(XDK).balanceOf(XDK_GPC_PAIR), rx1, "pair balance matches its reserve");
    }
}
