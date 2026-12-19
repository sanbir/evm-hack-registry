// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): claimRewards adds
// each payout to claimed[user][LP_TOKEN] instead of overwriting the checkpoint
// with the amount just paid. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/43025-h-01-any-user-being-the-first-to-claim-rewards-from-giantmev.sol";

// Patch verification for finding 43025 (claimed checkpoint overwritten with the
// last payout). The control (the attack succeeds on the original code) is the
// PoC's own test, test/43025-h-01-any-user-being-the-first-to-claim-rewards-from-giantmev_exp.sol.
//
// Run offline: forge test --offline -vv
contract GiantMevPoolClaimCheckpointPatchTest is Test {
    /// Same attack, patched pool: A's third claim pays the fair 5 ETH, so the
    /// exploit's require that it paid 10 ETH reverts and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        uint256 total = 2 * e.STAKE() + 3 * e.REWARD();
        vm.deal(address(this), total);

        vm.expectRevert(bytes("HARM: A's third claim paid double the fair 5 ETH share"));
        e.run{ value: total }();

        // run() reverted, so the working capital never stayed in the pool.
        assertEq(address(e.pool()).balance, 0, "run reverted, pool empty");
        assertEq(address(e.curatorA()).balance, 0, "A extracted nothing");
        assertEq(address(e.curatorB()).balance, 0, "B extracted nothing");

        // Replay the same three cycles without the exploit's buggy-value check:
        // A is paid 5 ETH each time (15 ETH total) and B can still claim 15 ETH.
        GiantMevAndFeesPool pool = new GiantMevAndFeesPool();
        Curator a = new Curator(pool);
        Curator b = new Curator(pool);
        vm.deal(address(this), 2 ether + 30 ether);
        a.stake{ value: 1 ether }();
        b.stake{ value: 1 ether }();

        pool.donateRewards{ value: 10 ether }();
        assertEq(a.claim(), 5 ether, "cycle1: fair share");
        pool.donateRewards{ value: 10 ether }();
        assertEq(a.claim(), 5 ether, "cycle2: fair increment");
        pool.donateRewards{ value: 10 ether }();
        assertEq(a.claim(), 5 ether, "cycle3: still the fair 5 ETH, not 10 ETH");
        assertEq(address(a).balance, 15 ether, "A collected the fair 15 ETH");
        assertEq(b.claim(), 15 ether, "B still receives the fair 15 ETH");
        assertEq(address(pool).balance, 2 ether, "only the two 1 ETH stakes remain");
        assertEq(pool.claimed(address(a), pool.LP_TOKEN()), 15 ether, "A checkpoint is the lifetime total");
    }

    /// Honest users: two equal holders who each claim after every cycle are paid
    /// their fair 5 ETH increment, and a holder who claims only at the end still
    /// receives the full 15 ETH share of the three cycles.
    function test_patched_repeatedClaimsPayFairShare() public {
        GiantMevAndFeesPool pool = new GiantMevAndFeesPool();
        Curator a = new Curator(pool);
        Curator b = new Curator(pool);

        vm.deal(address(this), 2 ether + 30 ether);
        a.stake{ value: 1 ether }();
        b.stake{ value: 1 ether }();

        pool.donateRewards{ value: 10 ether }();
        assertEq(a.claim(), 5 ether, "A cycle1");
        assertEq(b.claim(), 5 ether, "B cycle1");

        pool.donateRewards{ value: 10 ether }();
        assertEq(a.claim(), 5 ether, "A cycle2");
        assertEq(b.claim(), 5 ether, "B cycle2");

        pool.donateRewards{ value: 10 ether }();
        assertEq(a.claim(), 5 ether, "A cycle3");
        assertEq(b.claim(), 5 ether, "B cycle3");

        assertEq(address(a).balance, 15 ether, "A fair total");
        assertEq(address(b).balance, 15 ether, "B fair total");
        assertEq(address(pool).balance, 2 ether, "stakes remain");
        assertEq(pool.claimed(address(a), pool.LP_TOKEN()), 15 ether, "A lifetime claimed");
        assertEq(pool.claimed(address(b), pool.LP_TOKEN()), 15 ether, "B lifetime claimed");

        // A second claim with nothing newly accrued pays 0.
        assertEq(a.claim(), 0, "no extra payout after the checkpoint is current");
    }
}
