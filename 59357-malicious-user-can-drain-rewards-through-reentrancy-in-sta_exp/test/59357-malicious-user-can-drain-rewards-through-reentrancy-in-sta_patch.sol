// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingERC721.stake() and
// claim() carry an OpenZeppelin-style nonReentrant guard. The guard on stake() follows
// zModules commit 0a9a94b ("ZS-1 remove reentrancy for stake() and unstake()"); the guard
// on claim() is added only in this model (Zero left claim() unguarded). Everything else is
// unchanged from the vulnerable file, including the Exploit and MaliciousStaker.
import {
    Exploit,
    MiniToken,
    StakingERC721,
    MaliciousStaker,
    IStaking,
    IERC721Receiver
} from "../patch/src/test/59357-malicious-user-can-drain-rewards-through-reentrancy-in-sta.sol";

// Patch verification for finding 59357 (reentrancy in StakingERC721.stake()).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/59357-malicious-user-can-drain-rewards-through-reentrancy-in-sta_exp.sol.
//
// Run offline: forge test --offline -vv
contract PoC_59357_ReentrancyRewardTheft_Patch is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    uint256 internal constant STAKE_AMT = 1e18;
    uint256 internal constant ELAPSED = 1000;
    uint256 internal constant REWARD_FUND = 1_000_000 ether;

    /// Same attack, patched staking: the first re-entrant stake(0) fired from
    /// onERC721Received reverts, so no stale window is credited twice.
    function test_patched_exploitBlocked() public {
        // 1) The PoC's own Exploit.run(), unchanged: it now reverts as a whole.
        Exploit e = new Exploit();
        vm.expectRevert(StakingERC721.ReentrancyGuardReentrantCall.selector);
        e.run();
        assertEq(e.exploitRewards(), 0, "run() claimed nothing");
        assertEq(e.stolenExtra(), 0, "nothing stolen");

        // 2) The same calls step by step, so the pool and the attacker can be checked.
        MiniToken rewardToken = new MiniToken("RWD");
        StakingERC721 staking = new StakingERC721(rewardToken);
        MaliciousStaker attacker = new MaliciousStaker(IStaking(address(staking)));
        rewardToken.mint(address(staking), REWARD_FUND);

        attacker.initialStake(STAKE_AMT);
        staking.advanceTime(ELAPSED);

        vm.expectRevert(StakingERC721.ReentrancyGuardReentrantCall.selector);
        attacker.exploitStake();

        // Nothing was credited by the blocked cascade: owedRewards is still 0 and the
        // timestamp is still the initial stake's (the revert rolled back stake(0)).
        (uint256 staked, uint256 owed, uint256 last) = staking.stakers(address(attacker));
        assertEq(staked, STAKE_AMT, "stake unchanged");
        assertEq(owed, 0, "no rewards credited by the reentrant cascade");
        assertEq(last, 1, "timestamp unchanged");
        assertEq(rewardToken.balanceOf(address(staking)), REWARD_FUND, "reward pool intact");

        // The attacker can still claim, but only the fair single window: 1000 RWD, not 5000.
        attacker.claim();
        assertEq(rewardToken.balanceOf(address(attacker)), 1000 ether, "only the fair reward");
        assertEq(rewardToken.balanceOf(address(staking)), REWARD_FUND - 1000 ether, "pool pays only the fair reward");

        emit log_named_decimal_uint("patched claim (fair)", rewardToken.balanceOf(address(attacker)), 18);

        // 3) claim() from the same callback. The outer stake already holds the guard, so the
        // stale window is not paid a second time and the pool stays whole.
        MiniToken rewardToken2 = new MiniToken("RWD");
        StakingERC721 staking2 = new StakingERC721(rewardToken2);
        ClaimFromCallback claimer = new ClaimFromCallback(IStaking(address(staking2)));
        rewardToken2.mint(address(staking2), REWARD_FUND);
        claimer.initialStake(STAKE_AMT);
        staking2.advanceTime(ELAPSED);
        vm.expectRevert(StakingERC721.ReentrancyGuardReentrantCall.selector);
        claimer.stakeAndClaim();
        assertEq(rewardToken2.balanceOf(address(staking2)), REWARD_FUND, "claim reentry leaves the pool");
        assertEq(rewardToken2.balanceOf(address(claimer)), 0, "claim reentry paid nothing");
    }

    /// Honest stakers still work: repeated stakes accrue correctly (the guard is released
    /// after each call), a contract receiver that does not re-enter is still minted to,
    /// and claim() pays the exact accrued rewards.
    function test_patched_honestStakeAndClaimWork() public {
        MiniToken rewardToken = new MiniToken("RWD");
        StakingERC721 staking = new StakingERC721(rewardToken);
        rewardToken.mint(address(staking), REWARD_FUND);
        address alice = makeAddr("alice");

        // EOA staker: 2 tokens for 500 s, then 1 more token, then 100 s.
        vm.prank(alice);
        staking.stake(2e18);
        staking.advanceTime(500);
        vm.prank(alice);
        staking.stake(1e18); // accrues 500 s * 2 = 1000 RWD; guard was released by the first stake
        staking.advanceTime(100);
        vm.prank(alice);
        staking.claim(); // + 100 s * 3 = 300 RWD
        assertEq(rewardToken.balanceOf(alice), 1300 ether, "alice gets exactly her accrued rewards");
        assertEq(staking.nextTokenId(), 2, "one receipt per stake");

        // Contract staker whose onERC721Received does not re-enter (MaliciousStaker unarmed).
        MaliciousStaker bob = new MaliciousStaker(IStaking(address(staking)));
        bob.initialStake(1e18);
        staking.advanceTime(1000);
        bob.initialStake(0); // a second, non-reentrant stake from a contract receiver works
        bob.claim();
        assertEq(rewardToken.balanceOf(address(bob)), 1000 ether, "contract staker gets its fair reward");
        assertEq(staking.nextTokenId(), 4, "receipts minted to the contract receiver");
    }
}

/// Receiver whose mint callback calls claim() instead of stake(0).
contract ClaimFromCallback is IERC721Receiver {
    IStaking public immutable staking;
    bool public armed;

    constructor(IStaking _staking) {
        staking = _staking;
    }

    function initialStake(uint256 amount) external {
        staking.stake(amount);
    }

    function stakeAndClaim() external {
        armed = true;
        staking.stake(0);
    }

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        if (armed) staking.claim();
        return IERC721Receiver.onERC721Received.selector;
    }
}
