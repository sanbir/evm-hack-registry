// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {
    FalconHeavyExploit,
    IUniswapV2Pair,
    ATTACKER,
    FH,
    USDT,
    FH_USDT_PAIR,
    MOOLAH,
    FORK_BLOCK
} from "./FalconHeavy_exp.sol";

// Patch verification for the Falcon Heavy (FH) pair-burn exploit.
//
// The fix (patch/fix.diff): on a sell, FHToken._transfer() no longer burns 80% of the
// net amount out of the Pancake pair, no longer moves the other 20% from the pair to the
// treasury and no longer calls pair.sync(). A sell takes the seller's fee and forwards the
// rest to the pair, nothing else. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/contracts/FHToken.sol) compiled with the on-chain contract's
// exact compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and
// is the same code the EVM Playground runs in "Patched" mode.
//
// Run from the registry root (forks BSC through the "bsc" RPC alias in foundry.toml, like the PoC):
//   _shared/run_poc.sh 2026-08-FalconHeavy_exp -vv

address constant SLIPPAGE_WALLET = 0x776a12796E7922F8930c2bf1F2Da59f3FA62dd42;
address constant TREASURY_WALLET = 0x36ac7a082237fBfee9847cc4A56Bf7d49ead90C5;

contract FalconHeavyPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xdcf0dfe0053677a67610c6d08ea1f5c78df8ca37.hex";

    function setUp() public {
        vm.createSelectFork("bsc", FORK_BLOCK);
        vm.label(ATTACKER, "Attacker EOA");
        vm.label(FH, "FH");
        vm.label(USDT, "USDT");
        vm.label(FH_USDT_PAIR, "FH/USDT Pair");
        vm.label(MOOLAH, "Moolah");
    }

    function _applyPatch() internal {
        vm.etch(FH, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _runAttack() internal {
        FalconHeavyExploit exploit = new FalconHeavyExploit(ATTACKER);
        vm.prank(ATTACKER);
        exploit.attack();
    }

    /// Control: the unpatched FHToken lets the same attack drain the pair (same fork block).
    function test_vulnerable_pairDrained() public {
        uint256 pairUsdtBefore = IERC20(USDT).balanceOf(FH_USDT_PAIR);
        uint256 attackerBefore = IERC20(USDT).balanceOf(ATTACKER);

        _runAttack();

        uint256 profit = IERC20(USDT).balanceOf(ATTACKER) - attackerBefore;
        uint256 drained = pairUsdtBefore - IERC20(USDT).balanceOf(FH_USDT_PAIR);
        emit log_named_decimal_uint("vulnerable: pair USDT drained", drained, 18);
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        assertGt(profit, 19_000 ether, "vulnerable FH should let the pair be drained");
    }

    /// The patched token: the same attack reverts and the pair keeps its USDT.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairUsdtBefore = IERC20(USDT).balanceOf(FH_USDT_PAIR);
        uint256 pairFhBefore = IERC20(FH).balanceOf(FH_USDT_PAIR);
        uint256 attackerBefore = IERC20(USDT).balanceOf(ATTACKER);

        FalconHeavyExploit exploit = new FalconHeavyExploit(ATTACKER);
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("transferFrom reverted"));
        exploit.attack();

        emit log_named_decimal_uint("patched: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("patched: pair USDT after", IERC20(USDT).balanceOf(FH_USDT_PAIR), 18);
        emit log_named_decimal_uint("patched: attacker USDT profit", IERC20(USDT).balanceOf(ATTACKER) - attackerBefore, 18);
        assertEq(IERC20(USDT).balanceOf(FH_USDT_PAIR), pairUsdtBefore, "pair keeps its USDT");
        assertEq(IERC20(FH).balanceOf(FH_USDT_PAIR), pairFhBefore, "pair keeps its FH");
        assertEq(IERC20(USDT).balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
    }

    /// The patch keeps selling working: an honest holder sells FH into the pair, pays the
    /// sell fee, the pair receives the rest and the seller gets the fair x*y=k USDT amount.
    function test_patched_honestSellPaysFeeAndKeepsPairIntact() public {
        _applyPatch();
        address seller = makeAddr("seller");
        uint256 amount = 1_000 ether;
        deal(FH, seller, amount);

        (, uint256 sellFee,) = IFHFees(FH).getFeeInfo();
        uint256 fee = (amount * sellFee) / 10_000;
        uint256 net = amount - fee;

        _sellAndCheckBalances(seller, amount, fee, net);
        uint256 usdtOut = _completeSwap(seller, net);

        emit log_named_decimal_uint("patched: honest sell of 1000 FH, fee (FH)", fee, 18);
        emit log_named_decimal_uint("patched: honest sell of 1000 FH, USDT out", usdtOut, 18);
        assertEq(IERC20(USDT).balanceOf(seller), usdtOut, "seller paid at the pool price");
        assertGt(usdtOut, 0);
    }

    /// The sell only moves the seller's tokens: fee to SLIPPAGE_WALLET, the rest into the pair.
    function _sellAndCheckBalances(address seller, uint256 amount, uint256 fee, uint256 net) internal {
        uint256 pairFhBefore = IERC20(FH).balanceOf(FH_USDT_PAIR);
        uint256 slippageBefore = IERC20(FH).balanceOf(SLIPPAGE_WALLET);
        uint256 treasuryBefore = IERC20(FH).balanceOf(TREASURY_WALLET);
        uint256 supplyBefore = IERC20(FH).totalSupply();
        (uint112 rUsdt, uint112 rFh,) = IUniswapV2Pair(FH_USDT_PAIR).getReserves();

        vm.prank(seller);
        IERC20(FH).transfer(FH_USDT_PAIR, amount);

        assertEq(IERC20(FH).balanceOf(SLIPPAGE_WALLET), slippageBefore + fee, "sell fee charged");
        assertEq(IERC20(FH).balanceOf(FH_USDT_PAIR), pairFhBefore + net, "pair receives the net amount");
        assertEq(IERC20(FH).balanceOf(TREASURY_WALLET), treasuryBefore, "nothing taken from the pair for the treasury");
        assertEq(IERC20(FH).totalSupply(), supplyBefore, "nothing burned from the pair");
        (uint112 rUsdtAfter, uint112 rFhAfter,) = IUniswapV2Pair(FH_USDT_PAIR).getReserves();
        assertEq(rUsdtAfter, rUsdt, "reserves not re-synced by the token");
        assertEq(rFhAfter, rFh, "reserves not re-synced by the token");
    }

    /// Complete the swap the way a router would: the pair pays for the FH it received.
    function _completeSwap(address seller, uint256 net) internal returns (uint256 usdtOut) {
        (uint112 rUsdt, uint112 rFh,) = IUniswapV2Pair(FH_USDT_PAIR).getReserves();
        uint256 amountIn = IERC20(FH).balanceOf(FH_USDT_PAIR) - uint256(rFh);
        assertEq(amountIn, net, "the whole net amount is swap input");
        usdtOut = (amountIn * 9975 * uint256(rUsdt)) / (uint256(rFh) * 10_000 + amountIn * 9975);
        vm.prank(seller);
        IUniswapV2Pair(FH_USDT_PAIR).swap(usdtOut, 0, seller, new bytes(0));
    }
}

interface IFHFees {
    function getFeeInfo() external view returns (uint256 currentBuyFee, uint256 currentSellFee, uint256 priceDrop);
}
