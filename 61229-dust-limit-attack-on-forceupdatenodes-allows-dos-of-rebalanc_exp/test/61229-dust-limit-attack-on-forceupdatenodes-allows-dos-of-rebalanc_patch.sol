// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Middleware.forceUpdateNodes
// rejects a non-zero limitStake below one weight unit (1e12) and sets a node's pending
// flag only when the update changes its weight, the two checks Suzaku shipped in commit
// ee2bdd5. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/61229-dust-limit-attack-on-forceupdatenodes-allows-dos-of-rebalanc.sol";

// Patch verification for finding 61229 (dust limitStake in forceUpdateNodes blocks rebalancing).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61229-dust-limit-attack-on-forceupdatenodes-allows-dos-of-rebalanc_exp.sol.
//
// Run: forge test --offline -vv
contract DustForceUpdatePatchTest is Test {
    uint256 constant SHOULD_MOVE = 600e18;

    /// Same attack, patched Middleware: the 1-wei forceUpdateNodes reverts, no node is
    /// flagged pending, and the 600 rebalance goes through.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Middleware mid = exploit.mid();
        Stake stake = exploit.stake();

        vm.expectRevert(bytes("LimitStakeTooLow"));
        exploit.run();

        // The dust call left nothing behind: no pending flag, no blocked rebalance.
        assertFalse(mid.n0().pending(), "node 0 not pending");
        assertFalse(mid.n1().pending(), "node 1 not pending");
        assertFalse(mid.rebalanceReverted(), "rebalance not blocked");
        assertEq(exploit.stayed(), 0, "no stake recorded as stuck");

        // Replay the attack's steps one by one against the same patched Middleware.
        mid.fund(SHOULD_MOVE);
        vm.expectRevert(bytes("LimitStakeTooLow"));
        mid.forceUpdateNodes(1);
        uint256 moved = mid.rebalance(SHOULD_MOVE);

        assertEq(moved, SHOULD_MOVE, "rebalance moved 600");
        assertEq(stake.balanceOf(address(mid.n0())), 0, "node 0 emptied");
        assertEq(stake.balanceOf(address(this)), SHOULD_MOVE, "600 reached the rebalancer");
        assertFalse(mid.rebalanceReverted(), "rebalance not blocked");
    }

    /// The root-cause check: an update that passes the minimum (or uses no limit) but does
    /// not change a node's weight no longer marks the node pending, so the rebalance still runs.
    function test_patched_unchangedWeightDoesNotSetPending() public {
        Stake stake = new Stake();
        Middleware mid = new Middleware(stake, false);
        mid.fund(SHOULD_MOVE);
        uint256 w = mid.n0().weight();
        assertEq(w, 600e6, "weight is stake / 1e12");

        mid.forceUpdateNodes(1e12); // the smallest accepted limit
        mid.forceUpdateNodes(0); // no limit
        assertEq(mid.n0().weight(), w, "weight unchanged");
        assertFalse(mid.n0().pending(), "node 0 not pending");
        assertFalse(mid.n1().pending(), "node 1 not pending");

        assertEq(mid.rebalance(SHOULD_MOVE), SHOULD_MOVE, "rebalance moved 600");
        assertEq(stake.balanceOf(address(mid.n0())), 0, "node 0 emptied");
        assertEq(stake.balanceOf(address(this)), SHOULD_MOVE, "600 reached the rebalancer");
    }

    /// Honest flow: funding and partial rebalances work as before; any limit below one
    /// weight unit is rejected, the boundary 1e12 is accepted.
    function test_patched_rebalanceAndLimitBounds() public {
        Stake stake = new Stake();
        Middleware mid = new Middleware(stake, false);
        mid.fund(SHOULD_MOVE);

        assertEq(mid.rebalance(200e18), 200e18, "first rebalance");
        assertEq(mid.rebalance(400e18), 400e18, "second rebalance");
        assertEq(stake.balanceOf(address(mid.n0())), 0, "node 0 emptied");
        assertEq(mid.moved(), 400e18, "last move recorded");

        vm.expectRevert(bytes("LimitStakeTooLow"));
        mid.forceUpdateNodes(1e12 - 1);
        mid.forceUpdateNodes(1e12);
        assertFalse(mid.n0().pending(), "boundary limit accepted, nothing flagged");
    }
}
