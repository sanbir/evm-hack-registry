// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakedINTX._stake assigns the
// new id first and checkpoints it at the current accumulator, so a fresh xINTX is owed
// nothing for rewards notified before it existed. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    MiniERC20,
    StakedINTX,
    VictimStaker
} from "../patch/src/test/59428-incorrect-reward-updates-upon-xintx-minting-quantstamp-inten.sol";

// Patch verification for finding 59428 (IntentX StakedINTX._stake updates token id 0).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/59428-incorrect-reward-updates-upon-xintx-minting-quantstamp-inten_exp.sol
// (test_exploit_new_stake_takes_1000).
//
// Run: forge test --offline -vv
contract Finding59428PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched StakedINTX: the second mint is checkpointed at the accumulator,
    /// so its reward debt is 1,000 (not 0). The Exploit's own `require(rewardDebt == 0, "debt")`
    /// reverts and the whole run is rolled back: nothing reaches the attacker.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("debt"));
        e.run();

        // The run created everything itself, so a revert leaves no staking contract, no
        // reward pot and no payout: the attacker holds nothing.
        assertEq(address(e.staking()), address(0), "run rolled back");
        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(e.attackerId(), 0, "no attacker position");
    }

    /// The same sequence step by step against the patched contract, without the Exploit's
    /// bug-asserting requires: the later minter's claim pays 0, the early staker claims the
    /// full 1,000, and rewards notified after both mints are split 50/50.
    function test_patched_laterMinterGetsNothingEarlyStakerKeepsReward() public {
        MiniERC20 stakeToken = new MiniERC20("INTX", "INTX");
        MiniERC20 rewardToken = new MiniERC20("rINTX", "rINTX");
        StakedINTX staking = new StakedINTX(stakeToken, rewardToken);
        VictimStaker victim = new VictimStaker();

        stakeToken.mint(address(victim), 100 ether);
        uint256 victimId = victim.approveAndStake(stakeToken, staking, 100 ether);
        assertEq(victimId, 1, "first xINTX");
        assertEq(staking.rewardDebt(victimId), 0, "accumulator was 0 at the first mint");

        rewardToken.mint(address(this), 2_000 ether);
        rewardToken.approve(address(staking), type(uint256).max);
        staking.notifyReward(1_000 ether);
        assertEq(staking.accRewardPerToken(), 10e18, "1,000 over 100 staked");

        stakeToken.mint(address(this), 100 ether);
        stakeToken.approve(address(staking), 100 ether);
        uint256 laterId = staking.stake(100 ether);
        assertEq(laterId, 2, "second xINTX");
        assertEq(staking.rewardDebt(laterId), 1_000 ether, "new id checkpointed at the accumulator");
        assertEq(staking.rewardDebt(0), 0, "token id 0 untouched");
        assertEq(staking.totalStaked(), 200 ether, "both stakes recorded");
        assertEq(stakeToken.balanceOf(address(staking)), 200 ether, "INTX pulled in");

        uint256 before = rewardToken.balanceOf(address(this));
        staking.claim(laterId);
        assertEq(rewardToken.balanceOf(address(this)), before, "later minter is owed nothing");

        staking.claim(victimId);
        assertEq(rewardToken.balanceOf(address(victim)), 1_000 ether, "early staker keeps the 1,000");
        assertEq(rewardToken.balanceOf(address(staking)), 0, "pot paid out to the right staker");

        // Rewards after both mints are shared by stake: 500 each.
        staking.notifyReward(1_000 ether); // pulls the test contract's last 1,000
        assertEq(rewardToken.balanceOf(address(this)), before - 1_000 ether, "second reward funded");
        staking.claim(laterId);
        staking.claim(victimId);
        assertEq(rewardToken.balanceOf(address(this)), before - 500 ether, "later minter: half of the new reward");
        assertEq(rewardToken.balanceOf(address(victim)), 1_500 ether, "early staker: 1,000 + 500");
    }
}
