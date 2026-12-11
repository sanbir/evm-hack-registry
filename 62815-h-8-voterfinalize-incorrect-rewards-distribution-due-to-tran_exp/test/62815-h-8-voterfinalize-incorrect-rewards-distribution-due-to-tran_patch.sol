// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Voter.finalize calls
// distributor.setTokensPerInterval before it transfers the WETH, the order BMX shipped
// in deli-swap-contracts PR #20. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/62815-h-8-voterfinalize-incorrect-rewards-distribution-due-to-tran.sol";

// Patch verification for finding 62815 (Voter.finalize sends WETH before the rate update).
// The control (the staker is paid the whole pot on the original code) is the PoC's own test,
// test/62815-h-8-voterfinalize-incorrect-rewards-distribution-due-to-tran_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62815PatchTest is Test {
    uint256 internal constant TS = 1_700_000_000;
    uint256 internal constant WEEK = 7 days;
    uint256 internal constant POT = 7 days * 1 ether; // 604800 ether

    /// Same run, patched Voter: the old rate is settled while the distributor is still
    /// empty, so the staker is paid 0 and the exploit's own check reverts. Replaying the
    /// same steps without that check shows the pot stays on the distributor.
    function test_patched_exploitBlocked() public {
        vm.warp(TS);
        Exploit e = new Exploit();
        Token weth = e.weth();
        Distributor distributor = e.distributor();
        Voter voter = e.voter();

        vm.expectRevert(bytes("staker was not paid the whole pot"));
        e.run();

        // The run was rolled back: nothing was paid out.
        assertEq(weth.balanceOf(address(e)), 0, "staker paid nothing");
        assertEq(weth.balanceOf(address(distributor)), 0, "distributor untouched");

        // Same state the exploit builds (pot on the voter, old rate 1 ether/s, a week
        // since the last distribution), then the same finalize call.
        weth.mint(address(voter), POT);
        distributor.seed(1 ether, block.timestamp - WEEK);
        voter.finalize();

        assertEq(weth.balanceOf(address(e)), 0, "staker is not paid the pot immediately");
        assertEq(weth.balanceOf(address(distributor)), POT, "the whole pot stays on the distributor");
        assertEq(distributor.tokensPerInterval(), 1 ether, "new rate = pot / WEEK");
        assertEq(distributor.lastDistributionTime(), block.timestamp, "old week closed");
        assertEq(distributor.pendingRewards(), 0, "nothing pending");
        console2.log("staker paid at finalize (wei)", weth.balanceOf(address(e)));
        console2.log("left on distributor (wei)", weth.balanceOf(address(distributor)));
    }

    /// After the patched finalize, the pot streams over the week at the new rate:
    /// half after half a week, the rest after the full week.
    function test_patched_potStreamsOverTheWeek() public {
        vm.warp(TS);
        (Token weth, Distributor distributor, Tracker tracker, Voter voter) = _deploy();

        weth.mint(address(voter), POT);
        distributor.seed(1 ether, block.timestamp - WEEK);
        voter.finalize();
        assertEq(weth.balanceOf(address(this)), 0, "nothing paid at finalize");

        vm.warp(TS + WEEK / 2);
        tracker.updateRewards();
        assertEq(weth.balanceOf(address(this)), POT / 2, "half the pot after half a week");

        vm.warp(TS + WEEK);
        tracker.updateRewards();
        assertEq(weth.balanceOf(address(this)), POT, "whole pot after the week");
        assertEq(weth.balanceOf(address(distributor)), 0, "distributor drained exactly");
    }

    /// The old rate is still settled at finalize, from WETH that was already on the
    /// distributor (the previous epoch's rewards), not from the new pot.
    function test_patched_oldRateSettledFromPreviousBalance() public {
        vm.warp(TS);
        (Token weth, Distributor distributor,, Voter voter) = _deploy();

        weth.mint(address(distributor), 100 ether); // leftover of the previous epoch
        distributor.seed(1 ether, block.timestamp - 60); // 60 s accrued at the old rate
        weth.mint(address(voter), POT);
        voter.finalize();

        assertEq(weth.balanceOf(address(this)), 60 ether, "60 s at the old 1 ether/s");
        assertEq(weth.balanceOf(address(distributor)), 40 ether + POT, "leftover + the new pot");
        assertEq(distributor.tokensPerInterval(), POT / WEEK, "new rate");
    }

    function _deploy() internal returns (Token weth, Distributor distributor, Tracker tracker, Voter voter) {
        weth = new Token();
        distributor = new Distributor(weth);
        tracker = new Tracker(weth, distributor, address(this));
        voter = new Voter(weth, distributor);
        distributor.setTracker(address(tracker));
    }
}
