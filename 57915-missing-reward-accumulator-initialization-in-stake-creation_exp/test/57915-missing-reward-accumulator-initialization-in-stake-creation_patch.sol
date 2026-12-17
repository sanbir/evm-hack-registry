// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DIAWhitelistedStaking.stake()
// writes the global rewardAccumulator into the new store, and accrues that index only
// when a full day has elapsed, matching the guarded updater in lumina-staking a29131c.
// The Exploit and the run it performs are unchanged.
import "../patch/src/test/57915-missing-reward-accumulator-initialization-in-stake-creation.sol";

// Patch verification for finding 57915 (a new stake starts with a zero user index).
// The control (the theft succeeds on the original code) is the PoC's own test,
// test/57915-missing-reward-accumulator-initialization-in-stake-creation_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57915PatchTest is Test {
    uint256 internal constant PRINCIPAL = 10_000 ether;
    uint256 internal constant HISTORICAL_REWARDS = 1000 ether;

    /// Same run, patched staking: the new store starts at the global index 1000, so the
    /// claim pays 0, the exploit's check that it claimed 1000 fails, and the pool keeps
    /// the historical rewards.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakeToken token = e.token();
        DIAWhitelistedStaking staking = e.staking();
        assertEq(staking.rewardAccumulator(), 1000, "setup: historical index");
        assertEq(token.balanceOf(address(staking)), HISTORICAL_REWARDS, "setup: reward pool");

        vm.expectRevert(bytes("claimed 1000 historical"));
        e.run();

        // The run was rolled back: the pool and the staker are where they started.
        assertEq(token.balanceOf(address(staking)), HISTORICAL_REWARDS, "pool keeps 1000 WDIA");
        assertEq(token.balanceOf(address(e)), PRINCIPAL, "staker holds only its principal");
        assertEq(e.claimed(), 0, "nothing claimed");

        // The same calls made directly by the exploit contract: the stake records the
        // index, the claim pays nothing, the principal comes back, profit is 0.
        vm.startPrank(address(e));
        token.approve(address(staking), PRINCIPAL);
        uint256 index = staking.stake(PRINCIPAL);
        (, uint256 storedIndex,) = staking.stakingStores(index);
        assertEq(storedIndex, 1000, "new store starts at the global index");
        uint256 claimed = staking.claim(index);
        staking.unstakePrincipal(index);
        vm.stopPrank();

        assertEq(claimed, 0, "a new stake claims nothing historical");
        assertEq(token.balanceOf(address(e)), PRINCIPAL, "profit is 0");
        assertEq(token.balanceOf(address(staking)), HISTORICAL_REWARDS, "historical rewards stay");
        console2.log("patched claim (wei)", claimed);
        console2.log("pool after (wei)", token.balanceOf(address(staking)));
    }

    /// Honest stakers still earn exactly what accrues while they are staked: an early
    /// staker earns 3 days, a staker who joins after 2 days earns 1 day, at 100 per day.
    function test_patched_stakersEarnOnlyWhileStaked() public {
        StakeToken token = new StakeToken();
        DIAWhitelistedStaking staking = new DIAWhitelistedStaking(token, 1000);
        token.mint(address(staking), 1000 ether); // reward budget
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        token.mint(alice, PRINCIPAL);
        token.mint(bob, PRINCIPAL);

        vm.startPrank(alice);
        token.approve(address(staking), PRINCIPAL);
        uint256 aliceIndex = staking.stake(PRINCIPAL);
        vm.stopPrank();
        (, uint256 aliceStart,) = staking.stakingStores(aliceIndex);
        assertEq(aliceStart, 1000, "alice starts at the index 1000");

        vm.warp(block.timestamp + 2 days);

        vm.startPrank(bob);
        token.approve(address(staking), PRINCIPAL);
        uint256 bobIndex = staking.stake(PRINCIPAL);
        vm.stopPrank();
        (, uint256 bobStart,) = staking.stakingStores(bobIndex);
        // stake() accrues the 2 elapsed days first, so bob starts at 1200, not at the stale 1000.
        assertEq(staking.rewardAccumulator(), 1200, "index accrued at stake time");
        assertEq(bobStart, 1200, "bob starts at the current index");

        vm.warp(block.timestamp + 1 days);

        vm.prank(alice);
        uint256 aliceReward = staking.claim(aliceIndex);
        vm.prank(bob);
        uint256 bobReward = staking.claim(bobIndex);

        assertEq(aliceReward, 300 ether, "alice: 3 days * 100 * 10000 / 10000");
        assertEq(bobReward, 100 ether, "bob: 1 day * 100 * 10000 / 10000");
        assertEq(token.balanceOf(alice), 300 ether, "alice paid");
        assertEq(token.balanceOf(bob), 100 ether, "bob paid");

        // A second claim the same day pays nothing more; principal round-trips.
        vm.prank(bob);
        assertEq(staking.claim(bobIndex), 0, "no double claim");
        vm.prank(bob);
        staking.unstakePrincipal(bobIndex);
        assertEq(token.balanceOf(bob), PRINCIPAL + 100 ether, "bob: principal + 1 day");
        assertEq(token.balanceOf(address(staking)), PRINCIPAL + 600 ether, "alice principal + 600 left");

        // A stake 12 hours into an open day must not move the clock.
        StakeToken token2 = new StakeToken();
        DIAWhitelistedStaking staking2 = new DIAWhitelistedStaking(token2, 1000);
        token2.mint(address(staking2), 1000 ether);
        address carol = makeAddr("carol");
        address dave = makeAddr("dave");
        token2.mint(carol, PRINCIPAL);
        token2.mint(dave, PRINCIPAL);

        vm.startPrank(carol);
        token2.approve(address(staking2), PRINCIPAL);
        uint256 carolIndex = staking2.stake(PRINCIPAL);
        vm.stopPrank();
        uint256 opened = staking2.rewardLastUpdateTime();

        vm.warp(opened + 12 hours);
        vm.startPrank(dave);
        token2.approve(address(staking2), PRINCIPAL);
        staking2.stake(PRINCIPAL);
        vm.stopPrank();
        assertEq(staking2.rewardLastUpdateTime(), opened, "a partial day does not move the clock");
        assertEq(staking2.rewardAccumulator(), 1000, "index stays 1000 inside the day");

        vm.warp(opened + 1 days);
        vm.prank(carol);
        assertEq(staking2.claim(carolIndex), 100 ether, "carol still earns the open day");
    }
}
