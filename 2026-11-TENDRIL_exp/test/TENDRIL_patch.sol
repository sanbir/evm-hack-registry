// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {IERC20, TENDRILExploit} from "./TENDRIL_exp.sol";

// Patch verification for the TENDRIL (Nov 2026) sell-hook drain.
//
// The fix (patch/fix.diff): TENDRIL._transfer still sends the 30% sell tax to _poolControl,
// but no longer calls _poolControl.sellToken(amount) in the middle of the seller's transfer.
// That call is what let a seller make the controller dump into the pair, controlburn the
// pair's TENDRIL and sync the reserves before the seller's own 70% arrived.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/TENDRIL.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-11-TENDRIL_exp --match-path test/TENDRIL_patch.sol -vv

interface IPancakeRouterView {
    function getAmountsOut(uint256 amountIn, address[] calldata path) external view returns (uint256[] memory);
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

contract TENDRILPatchTest is Test {
    IERC20 constant USDT = IERC20(0x55d398326f99059fF775485246999027B3197955);
    IERC20 constant TENDRIL = IERC20(0xb1afDfD850DA168F2Cc9f742e11cdDa5273973d2);
    address constant PAIR = 0x5de082471f2A9f01a61E467A32837DeE830D99E0;
    address constant POOL_CONTROL = 0xd00be871EB7A5Cb8a69aea41E4c95AFFc92e54Fe;
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;
    IPancakeRouterView constant ROUTER = IPancakeRouterView(0x10ED43C718714eb63d5aA57B78B54704E256024E);

    // Same pre-held balance and holder as test/TENDRIL_exp.sol (relocated, not minted).
    uint256 constant PREHELD_TENDRIL = 33062475439772047220175412838;
    address constant AMMO_HOLDER = 0xc8Cb6A2aA825a576e1470479046056fe414eE0f8;

    string constant PATCHED_RUNTIME = "patch/runtime/0xb1afdfd850da168f2cc9f742e11cdda5273973d2.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 131653426);
        vm.label(address(TENDRIL), "TENDRIL");
        vm.label(PAIR, "TENDRIL/USDT pair");
        vm.label(POOL_CONTROL, "PoolControl");
    }

    function _applyPatch() internal {
        vm.etch(address(TENDRIL), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployExploit() internal returns (TENDRILExploit exploit) {
        exploit = new TENDRILExploit();
        vm.prank(AMMO_HOLDER);
        TENDRIL.transfer(address(exploit), PREHELD_TENDRIL);
    }

    /// Control: on the original token the same attack drains the pair's USDT.
    /// forge-config: default.evm_version = "cancun"
    function test_vulnerable_pairDrained() public {
        uint256 pairBefore = USDT.balanceOf(PAIR);
        TENDRILExploit exploit = _deployExploit();
        exploit.attack();

        uint256 profit = USDT.balanceOf(address(exploit));
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after ", USDT.balanceOf(PAIR), 18);
        emit log_named_decimal_uint("vulnerable: exploit profit  ", profit, 18);
        assertLt(USDT.balanceOf(PAIR), 1e18, "pair USDT drained");
        assertGt(profit, 300_000e18, "exploit profits");
    }

    /// Patched token: the same attack cannot repay its flash take and reverts; the pair keeps its USDT.
    /// forge-config: default.evm_version = "cancun"
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairUsdtBefore = USDT.balanceOf(PAIR);
        uint256 pairTendrilBefore = TENDRIL.balanceOf(PAIR);
        TENDRILExploit exploit = _deployExploit();

        vm.expectRevert(bytes("BEP20: transfer amount exceeds balance"));
        exploit.attack();

        emit log_named_decimal_uint("patched: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("patched: pair USDT after ", USDT.balanceOf(PAIR), 18);
        assertEq(USDT.balanceOf(PAIR), pairUsdtBefore, "pair keeps its USDT");
        assertEq(TENDRIL.balanceOf(PAIR), pairTendrilBefore, "pair TENDRIL not burned");
        assertEq(USDT.balanceOf(address(exploit)), 0, "exploit gains nothing");
    }

    /// Functionality: on the patched token an honest holder can still transfer and sell. The 30% tax still
    /// goes to the pool controller, the pair receives the 70% and pays the constant-product price for it.
    /// forge-config: default.evm_version = "cancun"
    function test_patched_honestSellStillWorks() public {
        _applyPatch();
        uint256 deadBefore = TENDRIL.balanceOf(DEAD);
        address seller = makeAddr("seller");
        uint256 sellAmount = 1_000_000_000e18; // 1B TENDRIL

        // A plain wallet-to-wallet transfer still works (records the referral as before).
        vm.prank(AMMO_HOLDER);
        TENDRIL.transfer(seller, sellAmount);
        assertEq(TENDRIL.balanceOf(seller), sellAmount, "transfer delivered");

        uint256 taxAmount = (sellAmount * 30) / 100;
        uint256 netIn = sellAmount - taxAmount;
        address[] memory path = new address[](2);
        path[0] = address(TENDRIL);
        path[1] = address(USDT);
        uint256 expectedOut = ROUTER.getAmountsOut(netIn, path)[1];

        uint256 pairTendrilBefore = TENDRIL.balanceOf(PAIR);
        uint256 pairUsdtBefore = USDT.balanceOf(PAIR);
        uint256 controlBefore = TENDRIL.balanceOf(POOL_CONTROL);

        vm.startPrank(seller);
        TENDRIL.approve(address(ROUTER), sellAmount);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(sellAmount, 0, path, seller, block.timestamp);
        vm.stopPrank();

        uint256 got = USDT.balanceOf(seller);
        emit log_named_decimal_uint("patched: honest seller USDT out", got, 18);
        emit log_named_decimal_uint("patched: tax to controller    ", TENDRIL.balanceOf(POOL_CONTROL) - controlBefore, 18);

        assertEq(TENDRIL.balanceOf(POOL_CONTROL) - controlBefore, taxAmount, "30% tax still collected");
        assertEq(TENDRIL.balanceOf(PAIR), pairTendrilBefore + netIn, "pair receives exactly the 70%, nothing burned");
        assertEq(TENDRIL.balanceOf(DEAD), deadBefore, "no controlburn");
        assertEq(got, expectedOut, "seller paid the constant-product price for the 70%");
        assertEq(USDT.balanceOf(PAIR), pairUsdtBefore - got, "pair pays out only that price");
        assertGt(got, 0, "sell works");
    }
}
