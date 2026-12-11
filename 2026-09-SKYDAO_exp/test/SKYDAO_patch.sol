// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {SKYDAOAttack, IPancakePair, IPancakeRouter} from "./SKYDAO_exp.sol";

// Patch verification for the SKYDAO (BNB Chain, 2026-09-30) sell-path burn + sync drain.
//
// The fix (patch/fix.diff): on a sell, SKYDAO._transfer no longer calls the pool controller's
// `sellToken(amount, ...)` in the middle of the transfer. That callout sold the tax, burned the
// seller's GROSS amount out of the pair (`controlburn`) and called `pair.sync()` before the
// seller's net 65% was credited, so the synced SKY reserve was the pre-sell reserve minus the
// net (2,854 wei in the attack) and the net was then priced against that. With the callout gone
// the 35% tax still goes to the controller, the net goes to the pair, and the pair's reserves
// are only updated by its own swap/sync, so the net is priced against the real reserve.
//
// patch/runtime/0x7eba33c7a0e555d115277ba4af04dfbb4f4fa70c.hex is patch/src/SKYDAO.sol
// compiled with the on-chain settings (solc 0.8.20, optimizer off, default EVM version);
// patch/build-runtime.sh rebuilds it. The original source compiled the same way reproduces the
// deployed runtime byte for byte apart from the metadata hash.
//
// No anvil_state.json for this PoC: like test/SKYDAO_exp.sol, this forks a live BSC RPC.
//   forge test --match-path test/SKYDAO_patch.sol -vv

address constant SKY_ADDR = 0x7eBa33c7a0e555D115277BA4Af04DFbB4F4Fa70c;
address constant DEAD = 0x000000000000000000000000000000000000dEaD;
address constant CONTROLLER = 0xEe5fDff6364dDe0A3C66dD38A4303cDd3D10730c; // results[8], unverified

contract SKYDAOPatchTest is Test {
    IERC20 internal constant USDT = IERC20(0x55d398326f99059fF775485246999027B3197955);
    IERC20 internal constant SKY = IERC20(SKY_ADDR);
    IPancakePair internal constant PAIR = IPancakePair(0x096e08ddA1E18625fFdfBae4BB65a414Aa7eC2c8);
    IPancakeRouter internal constant ROUTER = IPancakeRouter(0x10ED43C718714eb63d5aA57B78B54704E256024E);
    address internal constant MOOLAH = 0x8F73b65B4caAf64FBA2aF91cC5D4a2A1318E5D8C;

    uint256 internal constant FORK_BLOCK = 124_921_241; // same fork block as test/SKYDAO_exp.sol
    string internal constant PATCHED_RUNTIME = "patch/runtime/0x7eba33c7a0e555d115277ba4af04dfbb4f4fa70c.hex";

    function setUp() public {
        vm.createSelectFork("https://bsc-mainnet.public.blastapi.io", FORK_BLOCK);
        vm.label(SKY_ADDR, "SKYDAO");
        vm.label(address(PAIR), "SKYDAO_USDT_Pair");
        vm.label(address(ROUTER), "PancakeRouterV2");
        vm.label(MOOLAH, "Moolah");
        vm.label(CONTROLLER, "PoolController");
    }

    function _applyPatch() internal {
        vm.etch(SKY_ADDR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the original SKYDAO lets the same attack drain the pair's USDT.
    function test_vulnerable_pairDrained() public {
        uint256 pairUsdtBefore = USDT.balanceOf(address(PAIR));
        SKYDAOAttack atk = new SKYDAOAttack();
        uint256 profit = atk.attack();
        uint256 pairUsdtAfter = USDT.balanceOf(address(PAIR));

        emit log_named_decimal_uint("vulnerable: attacker profit USDT", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before    ", pairUsdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after     ", pairUsdtAfter, 18);
        assertGt(profit, 59_000e18, "attacker nets ~59,914 USDT");
        assertEq(pairUsdtAfter, 1, "pair keeps 1 wei of USDT");
    }

    /// The same attack against the patched SKYDAO: the final pair.swap fails the K check,
    /// the whole flash-loan transaction reverts, and the pair keeps its USDT.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairUsdtBefore = USDT.balanceOf(address(PAIR));
        uint256 pairSkyBefore = SKY.balanceOf(address(PAIR));
        uint256 moolahBefore = USDT.balanceOf(MOOLAH);

        SKYDAOAttack atk = new SKYDAOAttack();
        vm.expectRevert(bytes("Pancake: K"));
        atk.attack();

        emit log_named_decimal_uint("patched: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("patched: pair USDT after ", USDT.balanceOf(address(PAIR)), 18);
        assertEq(USDT.balanceOf(address(PAIR)), pairUsdtBefore, "pair keeps its USDT");
        assertEq(SKY.balanceOf(address(PAIR)), pairSkyBefore, "pair keeps its SKY");
        assertEq(USDT.balanceOf(MOOLAH), moolahBefore, "flash lender untouched");
        assertEq(USDT.balanceOf(address(atk)), 0, "attacker gets nothing");
    }

    /// The patched sell path still works for an honest seller: a router buy, then a router sell
    /// of the whole bag. The 35% sell tax still goes to the pool controller, nothing is burned out
    /// of the pair, the pair's stored reserves match its balances, and the seller gets the
    /// constant-product price for the net amount.
    function test_patched_honestBuyAndSellStillWork() public {
        _applyPatch();
        address user = makeAddr("honestUser");
        deal(address(USDT), user, 1_000e18);

        address[] memory buyPath = new address[](2);
        buyPath[0] = address(USDT);
        buyPath[1] = SKY_ADDR;
        address[] memory sellPath = new address[](2);
        sellPath[0] = SKY_ADDR;
        sellPath[1] = address(USDT);

        vm.startPrank(user);
        USDT.approve(address(ROUTER), type(uint256).max);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(1_000e18, 0, buyPath, user, block.timestamp);
        uint256 bag = SKY.balanceOf(user);
        assertGt(bag, 0, "buy delivered SKY");

        (uint112 r0Before, uint112 r1Before,) = PAIR.getReserves();
        uint256 deadBefore = SKY.balanceOf(DEAD);
        uint256 controllerBefore = SKY.balanceOf(CONTROLLER);
        uint256 net = bag - (bag * 35) / 100;
        // Uniswap V2 / PancakeSwap V2 getAmountOut with the 0.25% fee, against the pre-sell reserves.
        uint256 expectedOut = (net * 9975 * r0Before) / (uint256(r1Before) * 10000 + net * 9975);
        SKY.approve(address(ROUTER), type(uint256).max);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(bag, 0, sellPath, user, block.timestamp);
        vm.stopPrank();

        uint256 got = USDT.balanceOf(user);
        (uint112 r0, uint112 r1,) = PAIR.getReserves();

        emit log_named_decimal_uint("patched: SKY bought             ", bag, 18);
        emit log_named_decimal_uint("patched: USDT back from the sell", got, 18);
        emit log_named_decimal_uint("patched: sell tax to controller ", SKY.balanceOf(CONTROLLER) - controllerBefore, 18);

        assertEq(SKY.balanceOf(user), 0, "whole bag sold");
        assertEq(got, expectedOut, "seller gets the constant-product price for the net amount");
        assertLt(got, 1_000e18, "no free money: 35% buy and sell taxes");
        assertEq(SKY.balanceOf(CONTROLLER) - controllerBefore, (bag * 35) / 100, "sell tax still goes to the controller");
        assertEq(SKY.balanceOf(DEAD), deadBefore, "nothing burned out of the pair");
        assertEq(uint256(r0), USDT.balanceOf(address(PAIR)), "USDT reserve matches balance");
        assertEq(uint256(r1), SKY.balanceOf(address(PAIR)), "SKY reserve matches balance");
        assertEq(uint256(r1), uint256(r1Before) + net, "pair received the net SKY");
        assertEq(uint256(r0), uint256(r0Before) - got, "pair paid out exactly the seller's USDT");
    }
}
