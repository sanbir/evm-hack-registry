// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PriorityPool._withdraw no
// longer tracks `withdrawn` per branch; it derives `withdrawn = _amount - toWithdraw`
// after the queue and instant-withdraw branches, as Stake.Link shipped in commit 5f3d282.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/45292-instant-withdrawals-in-priority-pool-can-result-in-loss-of-f.sol";

// Patch verification for finding 45292 (instant withdrawals burn LST but strand the underlying).
// The control (the 500 tokens are stranded on the original code) is the PoC's own test,
// test/45292-instant-withdrawals-in-priority-pool-can-result-in-loss-of-f_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45292PatchTest is Test {
    /// Same run, patched PriorityPool: the instant withdrawal pays the proxy its 500 tokens,
    /// so the exploit's check that the proxy was NOT paid fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        StakingProxy proxy = e.proxy();
        PriorityPool priority = e.priority();
        StakingPool staking = e.staking();

        vm.expectRevert(bytes("proxy unexpectedly paid"));
        e.run();

        // The run was rolled back: nothing burned, nothing stranded.
        assertEq(proxy.lst(), 500, "LST not burned");
        assertEq(token.balanceOf(address(priority)), 0, "nothing stranded in PriorityPool");
        assertEq(token.balanceOf(address(staking)), 500, "backing still in StakingPool");

        // The same withdrawal outside the exploit's assertions: the holder is paid in full.
        priority.setAllowInstantWithdrawals(true);
        proxy.withdraw(500);
        assertEq(proxy.lst(), 0, "500 LST burned");
        assertEq(token.balanceOf(address(proxy)), 500, "proxy received 500 underlying");
        assertEq(token.balanceOf(address(priority)), 0, "PriorityPool keeps nothing");
        console2.log("proxy underlying after patched instant withdrawal");
        console2.log(token.balanceOf(address(proxy)));
    }

    /// Queue-only and mixed withdrawals still pay exactly what was taken from each source,
    /// and a withdrawal with instant withdrawals disabled and no queue pays nothing.
    function test_patched_queuedAndInstantWithdrawalsPayOut() public {
        Exploit e = new Exploit(); // 500 underlying in StakingPool
        Token token = e.token();
        PriorityPool priority = e.priority();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        // Instant withdrawals disabled, nothing queued: nothing withdrawn, nothing paid.
        assertEq(priority.withdrawFor(alice, 100), 0, "nothing withdrawn");
        assertEq(token.balanceOf(alice), 0, "nothing paid");

        // Queue path (unchanged behaviour): 200 queued deposits are handed out from PriorityPool.
        token.mint(address(priority), 200);
        vm.store(address(priority), bytes32(uint256(1)), bytes32(uint256(200))); // totalQueued (slot 1)
        assertEq(priority.totalQueued(), 200, "slot");
        assertEq(priority.withdrawFor(alice, 150), 150, "queue part");
        assertEq(token.balanceOf(alice), 150, "alice paid from queue");
        assertEq(priority.totalQueued(), 50, "queue reduced");

        // Mixed: 50 from the queue + 250 instant from StakingPool, all paid to bob.
        priority.setAllowInstantWithdrawals(true);
        assertEq(priority.withdrawFor(bob, 300), 300, "queue + instant");
        assertEq(token.balanceOf(bob), 300, "bob paid both parts");
        assertEq(priority.totalQueued(), 0, "queue drained");
        assertEq(token.balanceOf(address(e.staking())), 250, "250 taken from StakingPool");
        assertEq(token.balanceOf(address(priority)), 0, "PriorityPool keeps nothing");
    }
}
