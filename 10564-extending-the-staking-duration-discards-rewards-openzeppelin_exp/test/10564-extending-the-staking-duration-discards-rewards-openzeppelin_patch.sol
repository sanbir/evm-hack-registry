// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OgvStaking.extend() calls
// _collectRewards(msg.sender) before it rewrites rewardDebt, the change Origin shipped in
// ousd-governance PR #88. Everything else is the vulnerable file, including the Exploit.
import "../patch/src/test/10564-extending-the-staking-duration-discards-rewards-openzeppelin.sol";

// Patch verification for finding 10564 (extend() discards earned rewards).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/10564-extending-the-staking-duration-discards-rewards-openzeppelin_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding10564PatchTest is Test {
    /// Same run, patched staking: extend() pays Bob his 50 OGV, so the Exploit's
    /// require(bob was paid nothing) fails and nothing is stranded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Ogv ogv = e.ogv();
        OgvStaking staking = e.staking();
        uint256 stakingBefore = ogv.balanceOf(address(staking));
        assertEq(stakingBefore, 200 ether, "setup: two stakes of 100");

        vm.expectRevert(bytes("bob was paid nothing"));
        e.run();

        // The run is rolled back: no OGV is stranded in staking and Bob's stake is intact.
        assertEq(ogv.balanceOf(address(staking)), stakingBefore, "staking balance unchanged");
        assertEq(staking.balanceOf(address(e)), 100 ether, "bob's points intact");
    }

    /// The steps of Exploit.run() without its buggy-value requires, with this test as Bob:
    /// extend() now pays the 50 OGV Bob is owed instead of discarding it.
    function test_patched_extendPaysOwedRewards() public {
        Ogv ogv = new Ogv();
        RewardsSource source = new RewardsSource(ogv);
        OgvStaking staking = new OgvStaking(ogv, source);
        Alice alice = new Alice(staking);
        ogv.mint(address(this), 100 ether);
        staking.stake(100 ether, 7 days);
        ogv.mint(address(alice), 100 ether);
        alice.stake(100 ether, 7 days);

        ogv.mint(address(this), 100 ether);
        source.fund(100 ether);
        alice.collect();
        assertEq(staking.previewRewards(address(this)), 50 ether, "bob is owed 50");

        staking.extend(0, 14 days);
        assertEq(ogv.balanceOf(address(this)), 50 ether, "extend paid bob his 50");
        assertEq(staking.previewRewards(address(this)), 0, "nothing left owed");

        staking.collectRewards();
        assertEq(ogv.balanceOf(address(this)), 50 ether, "no double payment");
        assertEq(ogv.balanceOf(address(alice)), 50 ether, "alice paid 50");
        assertEq(ogv.balanceOf(address(staking)), 200 ether, "only the stakes remain, nothing stranded");
    }

    /// Honest flow: extend a lock, then a second reward round still splits 50/50 and
    /// the extended lockup is stored with the new end.
    function test_patched_extendThenNextRewardsSplitFairly() public {
        Ogv ogv = new Ogv();
        RewardsSource source = new RewardsSource(ogv);
        OgvStaking staking = new OgvStaking(ogv, source);
        Alice alice = new Alice(staking);
        ogv.mint(address(this), 100 ether);
        staking.stake(100 ether, 7 days);
        ogv.mint(address(alice), 100 ether);
        alice.stake(100 ether, 7 days);

        // Round 1: Bob extends while 100 OGV is pending; extend itself collects it.
        ogv.mint(address(this), 100 ether);
        source.fund(100 ether);
        staking.extend(0, 14 days);
        assertEq(ogv.balanceOf(address(this)), 50 ether, "extend paid bob's round-1 share");
        (, uint128 end,) = staking.lockups(address(this), 0);
        assertEq(uint256(end), block.timestamp + 14 days, "lockup extended");
        alice.collect();
        assertEq(ogv.balanceOf(address(alice)), 50 ether, "alice round-1 share");

        // Round 2: another 100 OGV, each collects 50 more.
        ogv.mint(address(this), 100 ether);
        source.fund(100 ether);
        assertEq(staking.previewRewards(address(this)), 50 ether, "bob owed round-2 share");
        staking.collectRewards();
        alice.collect();
        assertEq(ogv.balanceOf(address(this)), 100 ether, "bob total 100");
        assertEq(ogv.balanceOf(address(alice)), 100 ether, "alice total 100");
        assertEq(ogv.balanceOf(address(staking)), 200 ether, "staking holds only the stakes");
    }
}
