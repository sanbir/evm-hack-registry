// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LidoAdapter.withdraw asks
// findCheckpointHints for last index queue.getLastCheckpointIndex() instead of
// requestsToClaim.length + 1, the change Balmy shipped in earn-periphery pull 113.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/46432-the-hint-is-not-fetched-properly-from-lido-withdrawal-queue.sol";

// Patch verification for finding 46432 (Lido withdrawal hint searched to the request count).
// The control (the claim reverts and the 1 ETH stays in the queue on the original code) is
// the PoC's own test, test/46432-the-hint-is-not-fetched-properly-from-lido-withdrawal-queue_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46432PatchTest is Test {
    /// Same run, patched adapter: the hint is 555, the claim goes through, so the run's
    /// check that withdraw reverted fails. The same withdraw then pays the user 1 ETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Eth eth = e.eth();
        WithdrawalQueue queue = e.queue();
        LidoAdapter adapter = e.adapter();
        address user = address(e.user());

        vm.expectRevert(bytes("withdraw should revert"));
        e.run();

        // The run was rolled back, so the request is still claimable.
        assertEq(eth.balanceOf(address(queue)), 1 ether, "queue still holds the request's 1 ETH");
        assertFalse(queue.claimed(), "not claimed yet");

        // The same withdraw (the Exploit is the adapter's manager) now pays the user.
        vm.prank(address(e));
        (uint256 withdrawn, uint256 stillPending) = adapter.withdraw(1, address(eth), user);
        assertEq(withdrawn, 1 ether, "withdrawn");
        assertEq(stillPending, 0, "nothing pending");
        assertEq(eth.balanceOf(user), 1 ether, "user paid 1 ETH");
        assertEq(eth.balanceOf(address(queue)), 0, "queue paid out");
        assertTrue(queue.claimed(), "request claimed");
        console2.log("user balance after patched withdraw");
        console2.log(eth.balanceOf(user));
    }

    /// The patched adapter asks for hints over the queue's whole checkpoint range and the
    /// hint it gets is the request's checkpoint; the manager check and a second claim still behave.
    function test_patched_hintFromFullCheckpointRange() public {
        Exploit e = new Exploit();
        Eth eth = e.eth();
        WithdrawalQueue queue = e.queue();
        LidoAdapter adapter = e.adapter();
        address user = address(e.user());

        uint256[] memory ids = new uint256[](1);
        ids[0] = 59498;
        uint256 last = queue.getLastCheckpointIndex();
        assertEq(last, 562, "last checkpoint index");
        assertEq(queue.findCheckpointHints(ids, 1, last)[0], 555, "hint 555 over [1, 562]");

        // Only the manager may withdraw.
        vm.expectRevert(bytes("manager"));
        adapter.withdraw(1, address(eth), user);

        // The adapter passes last = 562 (not 2), so findCheckpointHints is called with it.
        vm.expectCall(address(queue), abi.encodeCall(WithdrawalQueue.findCheckpointHints, (ids, 1, last)));
        vm.prank(address(e));
        adapter.withdraw(1, address(eth), user);
        assertEq(eth.balanceOf(user), 1 ether, "paid once");

        // A second claim of the same request is still rejected by the queue.
        vm.prank(address(e));
        vm.expectRevert(bytes("BadHint"));
        adapter.withdraw(1, address(eth), user);
        assertEq(eth.balanceOf(user), 1 ether, "not paid twice");
    }
}
