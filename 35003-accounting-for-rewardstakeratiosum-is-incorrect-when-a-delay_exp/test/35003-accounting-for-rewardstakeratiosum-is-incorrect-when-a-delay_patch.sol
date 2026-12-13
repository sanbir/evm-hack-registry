// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CasimirManager.finalizeReport
// counts only the part of reportSweptBalance that no earlier report has counted
// (reportSweptBalance - accountedSweptBalance). A swept reward that is still unclaimed at
// the next report is neither added to rewardStakeRatioSum again nor subtracted from
// latestActiveBalanceAfterFee again. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/35003-accounting-for-rewardstakeratiosum-is-incorrect-when-a-delay.sol";

// Patch verification for finding 35003 (Casimir rewardStakeRatioSum counts an unclaimed
// delayed balance twice). The control (the overpay happens on the original code) is the
// PoC's own test, test/35003-accounting-for-rewardstakeratiosum-is-incorrect-when-a-delay_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35003PatchTest is Test {
    uint256 internal constant FAIR = 32100000000000000000; // 32 ETH + the 0.1 ETH gain counted once
    uint256 internal constant GROSS = 105 * 1e15; // 0.105 ETH beacon reward, 0.1 ETH after the 1/21 fee

    function _report(CasimirManager m, uint256 swept, uint256 active) internal {
        m.startReport(swept);
        m.syncValidators(active);
        m.finalizeReport();
    }

    /// Same Exploit, same three reports, patched manager: the third report adds nothing,
    /// so the run's check that it was paid the inflated 32.2003125 ETH fails and the whole
    /// run (including the unstake transfer) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CasimirManager m = e.manager();
        StakeToken t = e.token();

        vm.expectRevert(bytes("paid"));
        e.run();

        // Nothing left the pool.
        assertEq(t.balanceOf(address(m)), 33 ether, "pool keeps its 33 ETH");
        assertEq(t.balanceOf(address(e)), 0, "no payout to the exploit");

        // Replay the same three reports outside the reverted run and read the state.
        m.openStake();
        _report(m, 0, 32 ether + GROSS);
        assertEq(m.rewardStakeRatioSum(), 1003125000000000000, "report 1 counts the 0.1 ETH gain");
        _report(m, GROSS, 32 ether);
        _report(m, GROSS, 32 ether);
        assertEq(m.rewardStakeRatioSum(), 1003125000000000000, "unclaimed sweep is not counted again");
        assertEq(m.latestActiveBalanceAfterFee(), 32 ether, "balance tracker subtracted the sweep once");
        assertEq(m.accountedSweptBalance(), GROSS, "the unclaimed sweep is remembered as counted");

        uint256 quoted = m.previewUnstake(32 ether);
        assertEq(quoted, FAIR, "quote is the fair 32.1 ETH");
        assertEq(quoted, m.fairPayout(32 ether), "matches the one-count helper");

        // The unstake now pays the fair amount, not 32200312500000000000.
        address user = address(0xBEEF);
        uint256 paid = m.unstake(user);
        assertEq(paid, FAIR, "paid");
        assertEq(t.balanceOf(user), FAIR, "user receives 32.1 ETH");
        assertEq(t.balanceOf(address(m)), 33 ether - FAIR, "pool keeps the rest");
        console2.log("patched unstake paid", paid);
    }

    /// Honest flow: rewards keep accruing while an earlier sweep is unclaimed. A new beacon
    /// reward is still counted once, and a later sweep of it moves it out of the active
    /// balance without counting it again; repeated reports change nothing.
    function test_patched_newRewardsStillCountedOnce() public {
        StakeToken t = new StakeToken();
        CasimirManager m = new CasimirManager(t);
        t.mint(address(m), 33 ether);
        m.openStake();

        // 0.105 ETH reward on the beacon, then swept (unclaimed) and reported twice.
        _report(m, 0, 32 ether + GROSS);
        _report(m, GROSS, 32 ether);
        _report(m, GROSS, 32 ether);
        uint256 afterFirst = m.rewardStakeRatioSum();
        assertEq(afterFirst, 1003125000000000000, "first reward counted once");

        // A second 0.042 ETH reward appears on the beacon while the first sweep is unclaimed.
        uint256 gross2 = 42 * 1e15; // 0.04 ETH after the 1/21 fee
        _report(m, GROSS, 32 ether + gross2);
        uint256 afterSecond = m.rewardStakeRatioSum();
        assertEq(afterSecond, afterFirst + afterFirst * 0.04 ether / 32 ether, "second reward counted");
        assertEq(m.latestActiveBalanceAfterFee(), 32.04 ether, "tracker includes the new gain");

        // It is swept too: 0.147 ETH now waits in the EigenPod. Two more reports.
        _report(m, GROSS + gross2, 32 ether);
        _report(m, GROSS + gross2, 32 ether);
        assertEq(m.rewardStakeRatioSum(), afterSecond, "no recount of either sweep");
        assertEq(m.latestActiveBalanceAfterFee(), 32 ether, "both sweeps subtracted once");
        assertEq(m.latestActiveRewards(), 0, "nothing left on the beacon");

        // The unstake pays 32 ETH plus both gains: 32.1 ETH * (1 + 0.04 / 32).
        uint256 expected = 32 ether * afterSecond / 1e18;
        assertEq(expected, 32140125000000000000, "32.140125 ETH");
        assertEq(m.unstake(address(this)), expected, "paid");
        assertEq(t.balanceOf(address(this)), expected, "received");
        console2.log("honest unstake paid", expected);
    }

    /// Honest flow with a claim: the counted sweep is claimed out of the EigenPod (the swept
    /// balance drops back to 0). That report must still finalize and change nothing, and a
    /// later fresh beacon reward and its sweep are each counted once, from the new baseline.
    function test_patched_claimThenNewRewardCountedOnce() public {
        StakeToken t = new StakeToken();
        CasimirManager m = new CasimirManager(t);
        t.mint(address(m), 33 ether);
        m.openStake();

        // 0.105 ETH reward, swept, reported twice while unclaimed.
        _report(m, 0, 32 ether + GROSS);
        _report(m, GROSS, 32 ether);
        _report(m, GROSS, 32 ether);
        uint256 afterFirst = m.rewardStakeRatioSum();
        assertEq(afterFirst, 1003125000000000000, "first reward counted once");

        // The sweep is claimed: the pod balance falls from 0.105 ETH to 0.
        _report(m, 0, 32 ether);
        assertEq(m.rewardStakeRatioSum(), afterFirst, "claim adds nothing to the ratio");
        assertEq(m.latestActiveBalanceAfterFee(), 32 ether, "claim does not move the tracker");
        assertEq(m.latestActiveRewards(), 0, "nothing on the beacon");
        assertEq(m.accountedSweptBalance(), 0, "counted pod balance follows the claim down");
        _report(m, 0, 32 ether);
        assertEq(m.rewardStakeRatioSum(), afterFirst, "a quiet report after the claim changes nothing");

        // A fresh 0.042 ETH beacon reward (0.04 ETH after the fee) is counted once ...
        uint256 gross2 = 42 * 1e15;
        _report(m, 0, 32 ether + gross2);
        uint256 afterSecond = m.rewardStakeRatioSum();
        assertEq(afterSecond, afterFirst + afterFirst * 0.04 ether / 32 ether, "fresh reward counted");
        assertEq(m.latestActiveBalanceAfterFee(), 32.04 ether, "tracker includes the fresh gain");

        // ... and its sweep is not counted again, however many reports see it unclaimed.
        _report(m, gross2, 32 ether);
        _report(m, gross2, 32 ether);
        assertEq(m.rewardStakeRatioSum(), afterSecond, "fresh sweep not recounted");
        assertEq(m.latestActiveBalanceAfterFee(), 32 ether, "fresh sweep subtracted once");
        assertEq(m.accountedSweptBalance(), gross2, "new sweep counted from the post-claim baseline");

        uint256 expected = 32 ether * afterSecond / 1e18;
        assertEq(expected, 32140125000000000000, "32.140125 ETH");
        assertEq(m.unstake(address(this)), expected, "paid");
        console2.log("unstake after claim paid", expected);
    }
}
