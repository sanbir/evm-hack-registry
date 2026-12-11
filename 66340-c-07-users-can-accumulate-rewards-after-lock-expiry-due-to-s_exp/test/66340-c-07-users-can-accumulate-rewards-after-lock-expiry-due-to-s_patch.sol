// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VeRewards.getNewUserRewards
// takes the user's power from balanceOf(user), the live voting power that is 0 once
// unlockTime has passed, instead of balanceOfAt(user, uData.lastUserBlock), the stale
// checkpoint. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/66340-c-07-users-can-accumulate-rewards-after-lock-expiry-due-to-s.sol";

// Patch verification for finding 66340 (veRAAC rewards keep accruing after lock expiry).
// The control (the expired lock is paid on the original code) is the PoC's own test,
// test/66340-c-07-users-can-accumulate-rewards-after-lock-expiry-due-to-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66340PatchTest is Test {
    // VeRewards storage: slot 0 reward, 1 rewardPerTokenStored, 2 claimed, 3
    // `mapping(address => Lock) locks`; Lock is {power, unlockTime}, so unlockTime
    // sits at keccak256(user, 3) + 1.
    uint256 internal constant LOCKS_SLOT = 3;

    /// Same attack, patched rewards: the expired lock earns 0, so the exploit's own
    /// check that it was paid the stale 1000 ether fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        VeRewards ve = e.ve();
        assertEq(token.balanceOf(address(ve)), 1000 ether, "setup: pool funded");

        vm.expectRevert(bytes("stale rewards"));
        e.run();

        // Nothing left the pool.
        assertEq(token.balanceOf(address(ve)), 1000 ether, "pool keeps 1000");
        assertEq(token.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(ve.claimed(), 0, "no claim recorded");

        // Rebuild the exploit's state step by step: the stale checkpoint still says
        // 1000 ether, but the patched formula pays on the live power, which is 0.
        ve.lock(address(this), 1000 ether);
        ve.notify(1e18);
        assertEq(ve.balanceOfAt(address(this), 0), 1000 ether, "checkpoint still 1000");
        assertEq(ve.balanceOf(address(this)), 0, "live power 0");
        assertEq(ve.getNewUserRewards(address(this), address(token)), 0, "expired lock earns 0");
        uint256 paid = ve.claim(address(this));
        assertEq(paid, 0, "claim pays 0");
        assertEq(token.balanceOf(address(this)), 0, "attacker still 0");
        assertEq(token.balanceOf(address(ve)), 1000 ether, "pool still 1000");
        console2.log("patched claim on expired lock (wei)", paid);
        console2.log("pool balance after (wei)", token.balanceOf(address(ve)));
    }

    /// An active lock still earns: power times the reward index, paid out by claim.
    /// Once the same lock expires it stops earning.
    function test_patched_activeLockStillEarns() public {
        RewardToken token = new RewardToken();
        VeRewards ve = new VeRewards(token);
        address user = makeAddr("user");

        ve.lock(user, 100 ether);
        // The model's lock() always writes unlockTime 0; give this lock a week left.
        uint256 unlockTime = block.timestamp + 7 days;
        vm.store(address(ve), bytes32(uint256(keccak256(abi.encode(user, LOCKS_SLOT))) + 1), bytes32(unlockTime));
        (uint256 power, uint256 storedUnlock) = ve.locks(user);
        assertEq(power, 100 ether, "power");
        assertEq(storedUnlock, unlockTime, "unlockTime set");
        assertEq(ve.balanceOf(user), 100 ether, "live power 100");

        ve.notify(1e18);
        assertEq(ve.getNewUserRewards(user, address(token)), 100 ether, "100 power x 1e18 index");
        assertEq(ve.claim(user), 100 ether, "claim pays 100");
        assertEq(token.balanceOf(user), 100 ether, "user received 100");
        assertEq(token.balanceOf(address(ve)), 900 ether, "pool 900 left");
        console2.log("active lock paid (wei)", token.balanceOf(user));

        // After unlockTime the same lock earns nothing more.
        vm.warp(unlockTime);
        assertEq(ve.balanceOf(user), 0, "expired");
        assertEq(ve.getNewUserRewards(user, address(token)), 0, "no rewards after expiry");
    }
}
