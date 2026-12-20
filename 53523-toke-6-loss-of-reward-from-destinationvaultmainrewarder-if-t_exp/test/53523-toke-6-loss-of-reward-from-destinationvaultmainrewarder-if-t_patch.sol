// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AutoPool._manageQueuesForDestination
// no longer pops a zero-balance destination from debtReportQueue, as Tokemak shipped for
// TOKE-6 (commit b381a683). Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/53523-toke-6-loss-of-reward-from-destinationvaultmainrewarder-if-t.sol";

// Patch verification for finding 53523 (TOKE-6: empty destination dropped from debt reporting).
// The control (the 250 is dropped on the original code) is the PoC's own test,
// test/53523-toke-6-loss-of-reward-from-destinationvaultmainrewarder-if-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53523PatchTest is Test {
    uint256 internal constant REWARD = 250 ether;
    uint256 internal constant STAKE = 1_000 ether;

    /// Same run, patched AutoPool: the emptied destination stays on debtReportQueue, so
    /// the exploit's check that the queue is empty reverts. Replaying the same sequence
    /// without that check, updateDebtReporting claims the 250 into totalIdle.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AutoPool pool = e.pool();
        RewardToken token = e.token();

        vm.expectRevert(bytes("popped"));
        e.run();

        // The run was rolled back: nothing loaded, nothing lost.
        assertEq(e.lost(), 0, "lost");
        assertEq(pool.totalIdle(), 0, "idle before replay");
        assertEq(token.balanceOf(address(pool.rewarder())), 0, "rewarder empty before replay");

        // Same sequence the exploit runs, without the buggy empty-queue require.
        pool.load(STAKE, REWARD);
        pool.flashRebalanceOut();
        assertEq(pool.destBalance(), 0, "emptied");
        assertEq(pool.debtReportQueue().length(), 1, "still queued");
        assertTrue(pool.debtReportQueue().contains(pool.destination()), "destination kept");
        assertEq(pool.withdrawalQueue().length(), 0, "withdrawal queue popped");
        assertEq(pool.rewarder().rewards(address(pool)), REWARD, "unclaimed until report");
        assertEq(token.balanceOf(address(pool.rewarder())), REWARD, "rewarder still holds 250");

        pool.updateDebtReporting();
        assertEq(pool.totalIdle(), REWARD, "idle after report");
        assertEq(token.balanceOf(address(pool)), REWARD, "pool received 250");
        assertEq(token.balanceOf(address(pool.rewarder())), 0, "rewarder emptied");
        assertEq(pool.rewarder().rewards(address(pool)), 0, "claimed");
        console2.log("patched idle after report", pool.totalIdle());
    }

    /// An emptied destination still reports: after a full exit the next debt report
    /// claims the rewarder balance into totalIdle. The PoC's claim-before-remove
    /// control path still credits 250 on the exit itself.
    function test_patched_emptyDestinationStillReportsRewards() public {
        RewardToken token = new RewardToken();
        AutoPool pool = new AutoPool(token, false);

        pool.load(STAKE, REWARD);
        assertEq(pool.debtReportQueue().length(), 1, "queued");
        pool.flashRebalanceOut();
        assertEq(pool.totalIdle(), 0, "exit does not claim");
        assertEq(pool.debtReportQueue().length(), 1, "kept for reporting");
        assertEq(token.balanceOf(address(pool.rewarder())), REWARD, "rewarder holds 250");

        pool.updateDebtReporting();
        assertEq(pool.totalIdle(), REWARD, "report credits 250");
        assertEq(token.balanceOf(address(pool)), REWARD, "pool holds 250");
        assertEq(token.balanceOf(address(pool.rewarder())), 0, "rewarder paid out");

        AutoPool control = new AutoPool(token, true);
        control.load(STAKE, REWARD);
        control.flashRebalanceOut();
        assertEq(control.totalIdle(), REWARD, "control still claims on exit");
        assertEq(token.balanceOf(address(control.rewarder())), 0, "control rewarder empty");
    }
}
