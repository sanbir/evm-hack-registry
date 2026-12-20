// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PledgeAgent now
// accounts for undelegated coin rewards and sends that share to SYSTEM_REWARD,
// the change CoreDAO shipped in commit d2dfe11. Everything else is byte-for-byte
// the vulnerable file, including the Exploit, FixedAgent, and the run it performs.
import "../patch/src/test/50907-undelegated-coins-are-not-considered-on-the-reward-distribut.sol";

// Patch verification for finding 50907 (undelegated coins omitted from reward
// distribution). The control (the miner is paid 100 CORE and 50 CORE stays
// unaccounted on the original code) is the PoC's own test,
// test/50907-undelegated-coins-are-not-considered-on-the-reward-distribut_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding50907PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant SYSTEM_REWARD = 0x0000000000000000000000000000000000005E77;

    /// Same run, patched PledgeAgent: the 50 CORE undelegated share leaves the
    /// agent for SYSTEM_REWARD, so the exploit's check that 900 CORE remains
    /// reverts and nothing is marked as a shortfall.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Core core = e.core();
        PledgeAgent buggy = e.buggy();
        Harm harm = e.harm();
        Miner miner = e.miner();

        vm.expectRevert(bytes("stuck share"));
        e.run();

        // The run was rolled back: no SHORT marked, miner unpaid, agent still funded.
        assertEq(harm.balanceOf(SINK), 0, "nothing marked");
        assertEq(core.balanceOf(address(miner)), 0, "miner unpaid after revert");
        assertEq(core.balanceOf(address(buggy)), 1000 ether, "agent still holds the pool");
        assertEq(core.balanceOf(SYSTEM_REWARD), 0, "system unpaid after revert");

        // The same seeded state the exploit builds now accounts for the 50 coins.
        uint256 paid = buggy.distributePowerReward(address(miner));
        assertEq(paid, 100 ether, "miner still paid the delegated share");
        assertEq(core.balanceOf(address(miner)), 100 ether, "miner holds 100");
        assertEq(core.balanceOf(SYSTEM_REWARD), 50 ether, "undelegated share to system");
        assertEq(buggy.remainReward(), 850 ether, "remain reduced by 100 + 50");
        assertEq(core.balanceOf(address(buggy)), 850 ether, "agent holds 850");
        assertEq(buggy.rewardMap(address(miner)), 100 ether, "rewardMap miner share");

        console2.log("patched miner paid");
        console2.log(paid);
        console2.log("patched system reward");
        console2.log(core.balanceOf(SYSTEM_REWARD));
        console2.log("patched remainReward");
        console2.log(buggy.remainReward());
        console2.log("patched left in agent");
        console2.log(core.balanceOf(address(buggy)));
    }

    /// Honest distribution still pays the miner the delegated share. With no
    /// undelegated coins the system receives nothing and remain drops by the
    /// miner payment only. With undelegated coins the extra share goes to the
    /// system, not to the miner.
    function test_patched_distributionStillPaysMiner() public {
        Core core = new Core();
        PledgeAgent agent = new PledgeAgent(address(core));
        Miner miner = new Miner();

        agent.seed(100, 0, 10000, 1000 ether, 1000);
        uint256 paid = agent.distributePowerReward(address(miner));
        assertEq(paid, 100 ether, "delegated-only payout");
        assertEq(core.balanceOf(address(miner)), 100 ether, "miner holds 100");
        assertEq(core.balanceOf(SYSTEM_REWARD), 0, "no undelegated share");
        assertEq(agent.remainReward(), 900 ether, "remain after miner only");
        assertEq(core.balanceOf(address(agent)), 900 ether, "agent holds 900");

        Core core2 = new Core();
        PledgeAgent agent2 = new PledgeAgent(address(core2));
        Miner miner2 = new Miner();
        agent2.seed(100, 50, 10000, 1000 ether, 1000);
        uint256 paid2 = agent2.distributePowerReward(address(miner2));
        assertEq(paid2, 100 ether, "miner payout unchanged");
        assertEq(core2.balanceOf(address(miner2)), 100 ether, "miner still 100");
        assertEq(core2.balanceOf(SYSTEM_REWARD), 50 ether, "system receives 50");
        assertEq(agent2.remainReward(), 850 ether, "remain after miner and system");
        assertEq(core2.balanceOf(address(agent2)), 850 ether, "agent holds 850");
        assertEq(agent2.rewardMap(address(miner2)), 100 ether, "rewardMap is miner share");
    }
}
