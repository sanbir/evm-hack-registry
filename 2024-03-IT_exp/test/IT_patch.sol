// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {IT_Drain} from "./IT_exp.sol";

// Patch verification for the IntrospectionToken (IT) drain (BSC, Mar 2024).
//
// The fix (patch/fix.diff): BEP20._transfer no longer calls mintToPoolIfNeeded(amount)
// when the IT/USDT pair is the sender. The pair transfers IT out of swap() before it
// checks K, so IT minted into the pair at that moment counted as swap input the caller
// could take out as USDT. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/...) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// The attack is the Playground's exploit contract (IT_Drain in test/IT_exp.sol), a
// verbatim copy of the DeFiHackLabs inline attack.
//
// Run offline: _shared/run_poc.sh 2024-03-IT_exp --match-path test/IT_patch.sol -vv

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function totalSupply() external view returns (uint256);
}

interface IPair {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata data) external;
}

contract ITPatchTest is Test {
    IToken constant USDT = IToken(0x55d398326f99059fF775485246999027B3197955);
    IToken constant IT = IToken(0x1AC5Fac863c0a026e029B173f2AE4D33938AB473); // token0
    IPair constant PAIR = IPair(0x7265553986a81c838867aA6B3625ABA97B961f00); // IT/USDT, token1 = USDT
    string constant PATCHED_RUNTIME = "patch/runtime/0x1ac5fac863c0a026e029b173f2ae4d33938ab473.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 36_934_258);
        vm.label(address(IT), "IntrospectionToken");
        vm.label(address(PAIR), "IT/USDT pair");
        vm.label(address(USDT), "USDT");
    }

    function _applyPatch() internal {
        vm.etch(address(IT), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched token lets the 9-swap loop drain the pair (same attack, same block).
    function test_vulnerable_drainsPairUsdt() public {
        uint256 pairUsdtBefore = USDT.balanceOf(address(PAIR));
        IT_Drain drain = new IT_Drain();
        drain.run();
        uint256 profit = USDT.balanceOf(address(drain));
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", USDT.balanceOf(address(PAIR)), 18);
        assertEq(profit, 13_356_873_044_389_055_648_103, "vulnerable token should be drained");
    }

    /// The patched token: the same attack reverts and the pair keeps its USDT and IT.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairUsdtBefore = USDT.balanceOf(address(PAIR));
        uint256 pairItBefore = IT.balanceOf(address(PAIR));
        uint256 supplyBefore = IT.totalSupply();
        IT_Drain drain = new IT_Drain();
        vm.expectRevert(bytes("BEP20: transfer amount exceeds balance"));
        drain.run();
        emit log_named_decimal_uint("patched: attacker USDT", USDT.balanceOf(address(drain)), 18);
        emit log_named_decimal_uint("patched: pair USDT after", USDT.balanceOf(address(PAIR)), 18);
        assertEq(USDT.balanceOf(address(drain)), 0, "attacker must not profit");
        assertEq(USDT.balanceOf(address(PAIR)), pairUsdtBefore, "pair keeps its USDT");
        assertEq(IT.balanceOf(address(PAIR)), pairItBefore, "pair keeps its IT");
        assertEq(IT.totalSupply(), supplyBefore, "no IT printed");
    }

    /// The patch keeps buying working: an honest buyer pays USDT into the pair and receives
    /// the constant-product amount of IT; the pair's IT balance only drops by that amount
    /// (no IT is minted into it), and its K grows by the fee as on any Pancake pair.
    function test_patched_honestBuyStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 usdtIn = 100 ether;
        deal(address(USDT), alice, usdtIn);

        (uint112 r0, uint112 r1,) = PAIR.getReserves();
        uint256 inWithFee = usdtIn * 9975;
        uint256 itOut = (inWithFee * r0) / (uint256(r1) * 10_000 + inWithFee); // PancakeLibrary.getAmountOut
        uint256 supplyBefore = IT.totalSupply();

        vm.startPrank(alice);
        USDT.transfer(address(PAIR), usdtIn);
        PAIR.swap(itOut, 0, alice, "");
        vm.stopPrank();

        (uint112 n0, uint112 n1,) = PAIR.getReserves();
        emit log_named_decimal_uint("patched: alice IT bought for 100 USDT", IT.balanceOf(alice), 18);
        assertEq(IT.balanceOf(alice), itOut, "buyer receives the quoted IT");
        assertEq(uint256(n0), uint256(r0) - itOut, "no IT minted into the pair");
        assertEq(uint256(n1), uint256(r1) + usdtIn, "pair holds the buyer's USDT");
        assertGe(uint256(n0) * n1, uint256(r0) * r1, "K holds");
        // the rest of the buy branch still runs: the owner's 5% of the bought amount is minted
        assertEq(IT.totalSupply(), supplyBefore + itOut / 20, "only the owner's 5% is minted");
    }
}
