// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): EigenPod.proofIsForValidTimestamp
// accepts `timestamp >= mostRecentWithdrawalTimestamp`, the fix EigenLayer shipped in
// Layr-Labs/eigenlayer-contracts PR #479 (commit 0d1c61a). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/40684-beacon-chain-withdrawals-that-occur-at-lastwithdrawaltimesta.sol";

// Patch verification for finding 40684 (beacon withdrawals at mostRecentWithdrawalTimestamp
// are stuck). The control (the 32 ETH gets stuck on the original code) is the PoC's own test,
// test/40684-beacon-chain-withdrawals-that-occur-at-lastwithdrawaltimesta_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40684PatchTest is Test {
    uint256 internal constant BEACON_ETH = 32 ether;
    string internal constant FIXED_MSG =
        "EigenPod.proofIsForValidTimestamp: beacon chain proof must be at or after mostRecentWithdrawalTimestamp";

    /// Same run, patched pod: the proof for the activation timestamp is accepted, so the
    /// exploit's check that it was rejected fails and no stuck ETH is marked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EigenPod pod = e.pod();
        PodOwner owner = e.owner();
        DelayedWithdrawalRouter router = e.router();
        StuckETHMarker marker = e.marker();

        vm.expectRevert(bytes("same-ts proof should fail under vulnerable guard"));
        e.run();

        // The run was rolled back: nothing marked as stuck.
        assertEq(marker.balanceOf(address(e)), 0, "no stuck ETH marked");
        assertEq(marker.totalSupply(), 0, "no stuck ETH marked (supply)");

        // Replay the same sequence step by step and check where the 32 ETH ends up.
        uint64 T = uint64(block.timestamp);
        owner.activate(pod);
        assertEq(pod.mostRecentWithdrawalTimestamp(), T, "activation stamped T");
        pod.creditBeaconWithdrawal(T, BEACON_ETH);
        assertEq(pod.podBalanceWei(), BEACON_ETH, "beacon ETH arrived after the sweep");

        assertTrue(owner.tryVerify(pod, T), "proof for T accepted");
        assertEq(router.delayed(address(owner)), BEACON_ETH, "32 ETH routed to the pod owner");
        assertEq(pod.podBalanceWei(), 0, "nothing left stuck in the pod");
        assertEq(pod.pendingBeaconWei(T), 0, "pending cleared");
        assertTrue(pod.processedTimestamp(T), "processed");
        console2.log("delayed to pod owner (wei)");
        console2.log(router.delayed(address(owner)));
    }

    /// The guard still does its job: withdrawals before the activation timestamp (already swept
    /// by activateRestaking) are rejected, later ones are accepted, nothing is paid twice.
    function test_patched_timestampGuardStillRejectsEarlierProofs() public {
        DelayedWithdrawalRouter router = new DelayedWithdrawalRouter();
        PodOwner owner = new PodOwner();
        EigenPod pod = new EigenPod(address(owner), router);

        vm.warp(1_000);
        // A withdrawal at 999 is in the pod before activation: activateRestaking sweeps it.
        pod.creditBeaconWithdrawal(999, 1 ether);
        owner.activate(pod);
        assertEq(pod.mostRecentWithdrawalTimestamp(), 1_000, "stamped");
        assertEq(router.delayed(address(owner)), 1 ether, "pre-activation ETH swept");
        assertEq(pod.podBalanceWei(), 0, "pod emptied");

        // Proving the swept withdrawal again is still rejected (it is before the stamp).
        vm.prank(address(owner));
        vm.expectRevert(bytes(FIXED_MSG));
        pod.verifyAndProcessWithdrawals(999);

        // A withdrawal at the stamp itself (the bug's case) is claimable once.
        pod.creditBeaconWithdrawal(1_000, BEACON_ETH);
        pod.verifyAndProcessWithdrawals(1_000);
        assertEq(router.delayed(address(owner)), 1 ether + BEACON_ETH, "same-timestamp withdrawal paid");
        vm.expectRevert(bytes("already processed"));
        pod.verifyAndProcessWithdrawals(1_000);

        // A later withdrawal is processed as before.
        vm.warp(2_000);
        pod.creditBeaconWithdrawal(2_000, 2 ether);
        pod.verifyAndProcessWithdrawals(2_000);
        assertEq(router.delayed(address(owner)), 1 ether + BEACON_ETH + 2 ether, "later withdrawal paid");
        assertEq(pod.podBalanceWei(), 0, "pod empty");
    }
}
