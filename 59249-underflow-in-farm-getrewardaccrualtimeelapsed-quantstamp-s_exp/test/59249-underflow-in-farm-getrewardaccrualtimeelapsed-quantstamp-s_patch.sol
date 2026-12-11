// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Farm keeps the start time in
// its own `farmStartTime` variable and `_getRewardAccrualTimeElapsed()` returns 0 before the
// start or before the first update, the fix Sperax shipped in Demeter-Protocol commit
// edb854e. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import {Exploit, MiniToken, Farm} from "../patch/src/test/59249-underflow-in-farm-getrewardaccrualtimeelapsed-quantstamp-s.sol";

// Patch verification for finding 59249 (underflow in Farm._getRewardAccrualTimeElapsed).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/59249-underflow-in-farm-getrewardaccrualtimeelapsed-quantstamp-s_exp.sol.
//
// Run (local, no fork): forge test --offline -vv
contract FarmUnderflowPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    uint256 internal constant REWARD_POOL = 1_000_000 ether;

    /// Same attack, patched Farm: the deposit before the start time accrues nothing, so the
    /// claim pays 0 and the reward pool stays in the Farm.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        MiniToken reward = e.reward();
        Farm farm = e.farm();
        assertEq(e.stolen(), 0, "claim pays nothing");
        assertEq(e.farmRewardAfter(), REWARD_POOL, "farm keeps the whole pool");
        assertEq(reward.balanceOf(ATTACKER), 0, "ATTACKER got nothing");
        assertEq(reward.balanceOf(address(farm)), REWARD_POOL, "farm reward balance intact");
        assertEq(farm.accRewardPerShare(), 0, "no rewards accrued");
        assertEq(farm.totalLiquidity(), 100 ether, "the deposit itself still went through");
    }

    function _newFarm(uint256 startTime, uint256 rate) internal returns (MiniToken reward, MiniToken lp, Farm farm) {
        reward = new MiniToken();
        lp = new MiniToken();
        farm = new Farm(reward, lp);
        reward.mint(address(farm), REWARD_POOL);
        farm.setupFarm(startTime, rate);
        lp.mint(ALICE, 100 ether);
        lp.mint(BOB, 300 ether);
        vm.prank(ALICE);
        lp.approve(address(farm), type(uint256).max);
        vm.prank(BOB);
        lp.approve(address(farm), type(uint256).max);
    }

    /// A farm that has already started pays rewardRate per second, shared pro rata.
    function test_patched_rewardsAccrueAndSplitAfterStart() public {
        (MiniToken reward,, Farm farm) = _newFarm(block.timestamp, 1 ether);

        vm.prank(ALICE);
        farm.deposit(100 ether); // first update: lastFundUpdateTime == 0 -> 0 elapsed
        vm.warp(block.timestamp + 100);
        vm.prank(ALICE);
        assertEq(farm.claim(), 100 ether, "sole depositor earns 100 s * 1/s");

        vm.prank(BOB);
        farm.deposit(300 ether); // 100 + 300 liquidity
        vm.warp(block.timestamp + 40);
        vm.prank(ALICE);
        assertEq(farm.claim(), 10 ether, "ALICE: 1/4 of 40");
        vm.prank(BOB);
        assertEq(farm.claim(), 30 ether, "BOB: 3/4 of 40");

        assertEq(reward.balanceOf(address(farm)), REWARD_POOL - 140 ether, "only accrued rewards left the farm");
    }

    /// A farm with a future start: deposits are open, nothing accrues before the start, and
    /// once it starts rewards accrue at rewardRate.
    function test_patched_futureStartAccruesNothingEarly() public {
        // Absolute times: under via-IR a `block.timestamp + x` local can be re-read after a warp.
        uint256 t0 = 1_000;
        uint256 start = t0 + 100;
        vm.warp(t0);
        (MiniToken reward,, Farm farm) = _newFarm(start, 1 ether);

        vm.prank(ALICE);
        farm.deposit(100 ether);
        vm.warp(t0 + 50); // still before the start
        vm.prank(ALICE);
        assertEq(farm.claim(), 0, "nothing accrues before the start");
        assertEq(reward.balanceOf(address(farm)), REWARD_POOL, "pool intact before the start");

        vm.warp(start + 10);
        vm.prank(ALICE);
        uint256 first = farm.claim();
        assertGt(first, 0, "rewards accrue once the farm has started");
        assertEq(first, 60 ether, "60 s since the last update (t0 + 50), not the whole pool");

        vm.warp(start + 110);
        vm.prank(ALICE);
        assertEq(farm.claim(), 100 ether, "100 s after the previous claim: 100 * 1/s");
        assertEq(reward.balanceOf(address(farm)), REWARD_POOL - first - 100 ether, "accounting adds up");
    }
}
