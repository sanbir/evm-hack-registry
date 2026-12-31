// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-ORAC.sol";

// Patch verification for the ORAC recyclePair() reserve-burn drain (BNB Chain, 2026-12-03).
//
// The fix (patch/fix.diff): recyclePair() sets `lastTime = block.timestamp` instead of
// `lastTime += 86400`. The first call after any number of missed days burns 0.25% of the pair's
// ORAC once and closes the gate for the next 24 hours; the missed days cannot be claimed in a batch.
//
// ORAC is the contract whose code is etched. patch/runtime/<address>.hex is the patched source
// compiled with the on-chain token's exact settings (the original source reproduces the deployed
// bytecode, so the patched runtime differs only by the fix, and the immutables usdtPair and
// _decimals are carried over); crypto-training's scripts/build-poc-patch.mjs builds it, and it is
// the same code the EVM Playground runs in "Patched" mode. vm.etch replaces only the code, so
// ORAC's storage (balances, lastTime) is preserved.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-ORAC_exp --match-path test/ORAC_patch.sol -vv

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IORACToken is IToken {
    function lastTime() external view returns (uint256);
    function recyclePair() external;
}

interface IStakingHelper {
    function buyORAC(uint256 usdtAmount, uint256 minTokenAmount) external;
}

interface IPairView {
    function getReserves() external view returns (uint112, uint112, uint32);
}

interface ISwapRouter {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
address constant DEAD = 0x000000000000000000000000000000000000dEaD;

contract ORAC_patch is Test {
    IToken constant USDT = IToken(0x55d398326f99059fF775485246999027B3197955);
    IORACToken constant ORAC = IORACToken(0xa204f98E95009537Cfa1D70e70c1214d83Ba0ca9);
    address constant PAIR = 0xb9fC1f801d27e6C75930A6246a58A6f643CdD06B; // token0 = USDT, token1 = ORAC
    IStakingHelper constant STAKING = IStakingHelper(0x68E00541aeEC7ee110E15b0cBe2f4fcFA8B720f3);
    ISwapRouter constant ROUTER = ISwapRouter(0x10ED43C718714eb63d5aA57B78B54704E256024E);
    address constant MOOLAH = 0x8F73b65B4caAf64FBA2aF91cC5D4a2A1318E5D8C;

    string constant PATCHED_RUNTIME = "patch/runtime/0xa204f98e95009537cfa1d70e70c1214d83ba0ca9.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 137_113_683);
        vm.label(address(USDT), "USDT");
        vm.label(address(ORAC), "ORAC");
        vm.label(PAIR, "ORAC/USDT pair");
        vm.label(address(STAKING), "ORAC Staking");
        vm.label(address(ROUTER), "PancakeRouter");
        vm.label(MOOLAH, "Lista Moolah");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(address(ORAC), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-ORAC.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original ORAC the Playground exploit takes 2,270.35 USDT out of the pair.
    function test_vulnerable_exploitDrainsPair() public {
        uint256 pairUsdtBefore = USDT.balanceOf(PAIR);
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);
        uint256 lastTimeBefore = ORAC.lastTime();

        Exploit exploit = new Exploit();
        exploit.run();

        uint256 gain = USDT.balanceOf(ATTACKER) - attackerBefore;
        uint256 pairLoss = pairUsdtBefore - USDT.balanceOf(PAIR);
        emit log_named_decimal_uint("vulnerable: attacker USDT gain", gain, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", USDT.balanceOf(PAIR), 18);
        emit log_named_uint("vulnerable: days lastTime moved", (ORAC.lastTime() - lastTimeBefore) / 86400);
        assertEq(gain, 2270_352472034279048696, "attacker gain on the original code");
        assertEq(pairLoss, gain, "all of the attacker's gain comes out of the pair");
        assertEq(ORAC.lastTime() - lastTimeBefore, 192 * 86400, "192 catch-up burns in one transaction");
    }

    /// Patched ORAC: the same exploit reverts; the pair keeps its USDT and its ORAC.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairUsdtBefore = USDT.balanceOf(PAIR);
        uint256 pairOracBefore = ORAC.balanceOf(PAIR);
        uint256 moolahUsdtBefore = USDT.balanceOf(MOOLAH);
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);
        uint256 lastTimeBefore = ORAC.lastTime();

        Exploit exploit = new Exploit();
        // Only one 0.25% burn lands, so the sell-back returns less USDT than was borrowed and
        // Moolah cannot pull the flash loan back ("transferFrom reverted"): the whole transaction reverts.
        vm.expectRevert(bytes("transferFrom reverted"));
        exploit.run();

        emit log_named_decimal_uint("patched: attacker USDT gain", USDT.balanceOf(ATTACKER) - attackerBefore, 18);
        emit log_named_decimal_uint("patched: pair USDT", USDT.balanceOf(PAIR), 18);
        assertEq(USDT.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(USDT.balanceOf(PAIR), pairUsdtBefore, "pair keeps its USDT");
        assertEq(ORAC.balanceOf(PAIR), pairOracBefore, "pair keeps its ORAC");
        assertEq(USDT.balanceOf(MOOLAH), moolahUsdtBefore, "lender keeps its USDT");
        assertEq(ORAC.lastTime(), lastTimeBefore, "nothing was recycled");
    }

    /// The fix does not depend on the flash loan failing. With its own capital (dealt, so nothing
    /// has to be repaid) the same round trip, 192 recyclePair() calls included, burns once and
    /// loses money; the pair ends with more USDT than it started with.
    function test_patched_ownCapitalRoundTripLoses() public {
        _applyPatch();
        uint256 usdtIn = USDT.balanceOf(MOOLAH) - 1e6;
        deal(address(USDT), address(this), usdtIn + 1e6);
        USDT.approve(address(ROUTER), type(uint256).max);
        ORAC.approve(address(ROUTER), type(uint256).max);
        uint256 pairUsdtBefore = USDT.balanceOf(PAIR);
        uint256 before = USDT.balanceOf(address(this));

        _swap(address(USDT), address(ORAC), usdtIn, address(STAKING));
        USDT.transfer(PAIR, 1e6);
        STAKING.buyORAC(0, 0);

        uint256 pairOracBefore = ORAC.balanceOf(PAIR);
        uint256 calls = (block.timestamp - ORAC.lastTime()) / 86400;
        for (uint256 i = 0; i < calls; i++) {
            ORAC.recyclePair();
        }
        uint256 burned = pairOracBefore - ORAC.balanceOf(PAIR);
        assertEq(calls, 192, "the exploit's loop count");
        assertEq(burned, pairOracBefore / 400, "192 calls burn 0.25% once, not 38%");
        assertEq(ORAC.lastTime(), block.timestamp, "the clock is at the present");

        _swap(address(ORAC), address(USDT), ORAC.balanceOf(address(this)), address(this));
        int256 net = int256(USDT.balanceOf(address(this))) - int256(before);
        emit log_named_uint("patched: recyclePair calls", calls);
        emit log_named_decimal_uint("patched: pair ORAC before the calls", pairOracBefore, 18);
        emit log_named_decimal_uint("patched: pair ORAC burned by the calls", burned, 18);
        emit log_named_decimal_int("patched: own-capital round trip net USDT", net, 18);
        assertLt(net, 0, "the round trip loses money");
        assertGt(USDT.balanceOf(PAIR), pairUsdtBefore, "the pair gains USDT (fees), it is not drained");
    }

    /// recyclePair() still does its job: one 0.25% burn of the pair's ORAC plus sync(), once per day.
    function test_patched_dailyRecycleStillWorks() public {
        _applyPatch();
        uint256 pairOrac = ORAC.balanceOf(PAIR);
        uint256 pairUsdt = USDT.balanceOf(PAIR);
        uint256 dead = ORAC.balanceOf(DEAD);

        // First call after the 192-day gap: exactly one burn, reserves synced, clock at now.
        vm.prank(address(0xB0B));
        ORAC.recyclePair();
        uint256 burn1 = pairOrac / 400;
        assertEq(ORAC.balanceOf(PAIR), pairOrac - burn1, "0.25% of the pair's ORAC is burned");
        assertEq(ORAC.balanceOf(DEAD), dead + burn1, "it goes to the dead address");
        assertEq(ORAC.lastTime(), block.timestamp, "lastTime is now");
        (uint112 r0, uint112 r1,) = IPairView(PAIR).getReserves();
        assertEq(r0, pairUsdt, "USDT reserve untouched");
        assertEq(r1, pairOrac - burn1, "ORAC reserve synced to the new balance");

        // Second call in the same block, and any call within 24 hours: nothing happens.
        ORAC.recyclePair();
        vm.warp(block.timestamp + 86399);
        ORAC.recyclePair();
        assertEq(ORAC.balanceOf(PAIR), pairOrac - burn1, "no second burn within a day");

        // One day after the last burn the gate opens again, for one burn.
        vm.warp(block.timestamp + 1);
        ORAC.recyclePair();
        uint256 burn2 = (pairOrac - burn1) / 400;
        assertEq(ORAC.balanceOf(PAIR), pairOrac - burn1 - burn2, "the next day's burn works");
        assertEq(ORAC.lastTime(), block.timestamp, "lastTime follows");
        ORAC.recyclePair();
        assertEq(ORAC.balanceOf(PAIR), pairOrac - burn1 - burn2, "and only once");
        emit log_named_decimal_uint("patched: first daily burn (ORAC)", burn1, 18);
        emit log_named_decimal_uint("patched: second daily burn (ORAC)", burn2, 18);
    }

    function _swap(address from, address to, uint256 amount, address receiver) internal {
        address[] memory path = new address[](2);
        (path[0], path[1]) = (from, to);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(amount, 0, path, receiver, block.timestamp);
    }
}
