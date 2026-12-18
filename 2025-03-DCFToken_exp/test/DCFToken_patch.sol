// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import {Test} from "forge-std/Test.sol";
import {Attack_Contract, IBEP20} from "./DCFToken_exp.sol";

// Patch verification for the DCF token (BSC, Nov 2024) pair-burn exploit.
//
// The fix (patch/fix.diff): DCF._transfer() no longer burns `(amount - fee) / deadCfg` DCF
// out of the PancakeSwap pair and sync()s it on every transfer to the pair; burnPair() is
// removed. The pair's DCF reserve then only moves through swaps and liquidity changes.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-03-DCFToken_exp --match-path test/DCFToken_patch.sol -vv

interface IPair {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 ts);
}

interface IRouter {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

interface IERC20Supply {
    function totalSupply() external view returns (uint256);
}

contract DCFTokenPatchTest is Test {
    address constant ATTACKER = 0x00c58434F247DFdCA49b9EE82f3013BAC96F60FF;
    address constant DCF = 0xA7e92345ddF541Aa5CF60feE2a0e721C50Ca1adb;
    address constant BUSD = 0x55d398326f99059fF775485246999027B3197955;
    address constant DCF_PAIR = 0x8487f846d59F8FB4f1285C64086b47e2626C01B6; // token0 BUSD, token1 DCF
    address constant ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
    string constant PATCHED_RUNTIME = "patch/runtime/0xa7e92345ddf541aa5cf60fee2a0e721c50ca1adb.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 44290969);
        vm.label(DCF, "DCF");
        vm.label(DCF_PAIR, "DCF/BUSD pair");
    }

    function _applyPatch() internal {
        vm.etch(DCF, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Same setup as DCFToken_exp.sol: the attacker deploys Attack_Contract and approves it
    /// to pull its DCF (exploit() uses transferFrom(tx.origin, ...)).
    function _deployAttack() internal returns (Attack_Contract attack) {
        vm.startPrank(ATTACKER, ATTACKER);
        // CREATE2: the fork state already has code at the plain CREATE address (the same
        // CreateCollision that makes DCFToken_exp.sol's setUp() fail offline).
        attack = new Attack_Contract{salt: bytes32(uint256(0xdcf))}();
        IBEP20(DCF).approve(address(attack), 416_258_263_298_472_398_299);
    }

    /// Control: on the original DCF the attack drains the pair's BUSD and keeps ~442k BUSD.
    function test_vulnerable_exploitDrainsPair() public {
        Attack_Contract attack = _deployAttack();
        uint256 pairBefore = IBEP20(BUSD).balanceOf(DCF_PAIR);
        attack.exploit();
        vm.stopPrank();
        uint256 profit = IBEP20(BUSD).balanceOf(address(attack));
        uint256 pairAfter = IBEP20(BUSD).balanceOf(DCF_PAIR);
        emit log_named_decimal_uint("vulnerable: attacker BUSD profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: DCF pair BUSD before", pairBefore, 18);
        emit log_named_decimal_uint("vulnerable: DCF pair BUSD after", pairAfter, 18);
        assertGt(profit, 400_000e18, "vulnerable DCF should let the attacker keep > 400k BUSD");
        assertLt(pairAfter, pairBefore / 1000, "vulnerable pair should be emptied of BUSD");
    }

    /// The patched DCF: the same attack reverts at the pair's K check; nothing is drained.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Attack_Contract attack = _deployAttack();
        uint256 pairBusdBefore = IBEP20(BUSD).balanceOf(DCF_PAIR);
        uint256 pairDcfBefore = IBEP20(DCF).balanceOf(DCF_PAIR);
        uint256 attackerDcfBefore = IBEP20(DCF).balanceOf(ATTACKER);

        vm.expectRevert(bytes("Pancake: K"));
        attack.exploit();
        vm.stopPrank();

        emit log_named_decimal_uint("patched: attacker BUSD", IBEP20(BUSD).balanceOf(address(attack)), 18);
        emit log_named_decimal_uint("patched: DCF pair BUSD after", IBEP20(BUSD).balanceOf(DCF_PAIR), 18);
        assertEq(IBEP20(BUSD).balanceOf(address(attack)), 0, "attacker gains no BUSD");
        assertEq(IBEP20(BUSD).balanceOf(DCF_PAIR), pairBusdBefore, "pair keeps all its BUSD");
        assertEq(IBEP20(DCF).balanceOf(DCF_PAIR), pairDcfBefore, "pair keeps all its DCF");
        assertEq(IBEP20(DCF).balanceOf(ATTACKER), attackerDcfBefore, "attacker DCF untouched");
    }

    /// The patch keeps selling working: an ordinary holder sells DCF through the router,
    /// pays the 5% fee and gets BUSD, and the pair's DCF reserve grows by the sold amount
    /// instead of losing half of it to a burn.
    function test_patched_sellThroughRouterStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 sellAmount = 10e18;
        deal(DCF, alice, sellAmount);

        (uint112 r0Before, uint112 r1Before,) = IPair(DCF_PAIR).getReserves();
        uint256 supplyBefore = IERC20Supply(DCF).totalSupply();

        address[] memory path = new address[](2);
        path[0] = DCF;
        path[1] = BUSD;
        vm.startPrank(alice);
        IBEP20(DCF).approve(ROUTER, sellAmount);
        IRouter(ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            sellAmount, 0, path, alice, block.timestamp
        );
        vm.stopPrank();

        (uint112 r0After, uint112 r1After,) = IPair(DCF_PAIR).getReserves();
        uint256 aliceBusd = IBEP20(BUSD).balanceOf(alice);
        emit log_named_decimal_uint("patched: alice BUSD for 10 DCF", aliceBusd, 18);
        emit log_named_decimal_uint("patched: pair DCF reserve before", r1Before, 18);
        emit log_named_decimal_uint("patched: pair DCF reserve after", r1After, 18);

        assertEq(IBEP20(DCF).balanceOf(alice), 0, "alice sold all her DCF");
        assertGt(aliceBusd, 0, "alice received BUSD");
        // The 5% fee (0.5 DCF) is sold by the token itself and the full 9.5 DCF net reaches the
        // pair: no DCF is burned out of the pool.
        assertEq(uint256(r1After), uint256(r1Before) + sellAmount, "pair DCF reserve grows by the whole sell");
        assertLt(r0After, r0Before, "pair pays BUSD out for it");
        assertEq(IERC20Supply(DCF).totalSupply(), supplyBefore, "no DCF burned");
    }
}
