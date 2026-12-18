// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "./JUDAO_exp.sol";

// Patch verification for the JUDAO (BSC, Apr 2026) sell-hook reserve drain.
//
// The fix (patch/fix.diff): in JUDAOToken._update's sell branch (to == basePair), the
// isBurnPair case no longer moves the sold amount of JUDAO out of the Pancake pair (half to
// 0xDead, half to the token), no longer calls pair.sync(), and no longer credits stakers
// with the JUDAO it took. The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/contracts/JUDAO.sol) compiled with the on-chain contract's exact compiler
// settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// The attack is the unchanged JUDAOExploit from test/JUDAO_exp.sol.
//
// Run offline: _shared/run_poc.sh 2026-04-JUDAO_exp --match-path test/JUDAO_patch.sol -vv

interface IJUDAOPatch {
    function getSellFee() external view returns (uint256 sellFee, bool isBurnPair, uint256 tokenAmount);
    function sync(bool isMining) external;
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

contract JUDAOPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xf55dff7898930a2d28cdbc39d615b1624ac86888.hex";
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 95_070_973);
        vm.label(JUDAO, "JUDAO");
        vm.label(JUDAO_USDT_PAIR, "JUDAO/USDT pair");
        vm.label(USDT_TOKEN, "USDT");
    }

    function _applyPatch() internal {
        vm.etch(JUDAO, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _reserves() internal view returns (uint256 usdtReserve, uint256 judaoReserve) {
        (uint112 r0, uint112 r1,) = IPancakePair(JUDAO_USDT_PAIR).getReserves();
        (usdtReserve, judaoReserve) = (uint256(r0), uint256(r1));
    }

    function _deployExploit() internal returns (JUDAOExploit exploit) {
        vm.deal(ATTACKER, 0);
        // The fork state already has code at this test's first CREATE address (the original
        // testExploit fails with CreateCollision there), so deploy with CREATE2 and a fixed salt.
        exploit = new JUDAOExploit{salt: bytes32(uint256(0x4a7564616f))}(ATTACKER);
    }

    /// Control: the unpatched token lets the same attack drain the pair (same fork block).
    function test_vulnerable_exploitDrainsPair() public {
        JUDAOExploit exploit = _deployExploit();
        uint256 attackerUsdtBefore = IERC20(USDT_TOKEN).balanceOf(ATTACKER);
        uint256 pairUsdtBefore = IERC20(USDT_TOKEN).balanceOf(JUDAO_USDT_PAIR);

        vm.prank(ATTACKER);
        exploit.attack();

        uint256 profit = IERC20(USDT_TOKEN).balanceOf(ATTACKER) - attackerUsdtBefore;
        uint256 pairUsdtAfter = IERC20(USDT_TOKEN).balanceOf(JUDAO_USDT_PAIR);
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: attacker BNB profit", ATTACKER.balance, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", pairUsdtAfter, 18);
        assertGt(profit, 200_000 ether, "vulnerable JUDAO pair should be drained");
        assertEq(ATTACKER.balance, 36 ether, "36 BNB forwarded");
    }

    /// The patched token: the same attack reverts and the pair keeps its USDT and JUDAO.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        JUDAOExploit exploit = _deployExploit();
        uint256 attackerUsdtBefore = IERC20(USDT_TOKEN).balanceOf(ATTACKER);
        uint256 pairUsdtBefore = IERC20(USDT_TOKEN).balanceOf(JUDAO_USDT_PAIR);
        (uint256 usdtReserveBefore, uint256 judaoReserveBefore) = _reserves();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("insufficient repayment"));
        exploit.attack();

        (uint256 usdtReserveAfter, uint256 judaoReserveAfter) = _reserves();
        emit log_named_decimal_uint("patched: pair USDT reserve", usdtReserveAfter, 18);
        emit log_named_decimal_uint("patched: pair JUDAO reserve", judaoReserveAfter, 18);
        assertEq(IERC20(USDT_TOKEN).balanceOf(ATTACKER), attackerUsdtBefore, "attacker gains no USDT");
        assertEq(ATTACKER.balance, 0, "attacker gains no BNB");
        assertEq(IERC20(USDT_TOKEN).balanceOf(JUDAO_USDT_PAIR), pairUsdtBefore, "pair keeps its USDT");
        assertEq(usdtReserveAfter, usdtReserveBefore, "USDT reserve unchanged");
        assertEq(judaoReserveAfter, judaoReserveBefore, "JUDAO reserve unchanged");
    }

    /// The patched token still trades: an honest user buys and sells through the router while
    /// getSellFee() reports isBurnPair. The sell pays its fees, nothing is burned out of the
    /// pair, and the pair's JUDAO reserve grows by the JUDAO sold instead of shrinking.
    function test_patched_sellNoLongerCutsReserve() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(USDT_TOKEN, alice, 100_000 ether);

        // Run today's mining first so the sell below only exercises the sell branch.
        IJUDAOPatch(JUDAO).sync(true);

        address[] memory buyPath = new address[](2);
        buyPath[0] = USDT_TOKEN;
        buyPath[1] = JUDAO;
        address[] memory sellPath = new address[](2);
        sellPath[0] = JUDAO;
        sellPath[1] = USDT_TOKEN;

        vm.startPrank(alice, alice);
        IERC20(USDT_TOKEN).approve(PANCAKE_ROUTER, type(uint256).max);
        IJUDAOPatch(JUDAO).approve(PANCAKE_ROUTER, type(uint256).max);
        IPancakeRouter(PANCAKE_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            100_000 ether, 0, buyPath, alice, block.timestamp
        );
        uint256 judaoBought = IJUDAOPatch(JUDAO).balanceOf(alice);
        assertGt(judaoBought, 0, "buy works");

        (, bool isBurnPair,) = IJUDAOPatch(JUDAO).getSellFee();
        assertTrue(isBurnPair, "the sell takes the isBurnPair branch");

        (, uint256 judaoReserveBefore) = _reserves();
        uint256 deadBefore = IJUDAOPatch(JUDAO).balanceOf(DEAD);
        IPancakeRouter(PANCAKE_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            judaoBought, 0, sellPath, alice, block.timestamp
        );
        vm.stopPrank();

        (, uint256 judaoReserveAfter) = _reserves();
        uint256 usdtBack = IERC20(USDT_TOKEN).balanceOf(alice);
        emit log_named_decimal_uint("patched: JUDAO bought", judaoBought, 18);
        emit log_named_decimal_uint("patched: USDT back from selling it", usdtBack, 18);
        emit log_named_decimal_uint("patched: pair JUDAO reserve before sell", judaoReserveBefore, 18);
        emit log_named_decimal_uint("patched: pair JUDAO reserve after sell", judaoReserveAfter, 18);
        assertGt(usdtBack, 90_000 ether, "an honest round trip only pays the fees");
        assertLt(usdtBack, 100_000 ether, "and makes no profit");
        assertEq(IJUDAOPatch(JUDAO).balanceOf(DEAD), deadBefore, "no JUDAO is burned out of the pair");
        assertGt(judaoReserveAfter, judaoReserveBefore, "the sold JUDAO is added to the reserve, not cut from it");
    }
}
