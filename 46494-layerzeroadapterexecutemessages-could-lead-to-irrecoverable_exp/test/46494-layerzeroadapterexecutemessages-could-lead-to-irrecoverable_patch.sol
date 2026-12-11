// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LayerZeroAdapter.executeMessages
// executes the LAST pending message, the same element its pop() removes, as Cantina
// recommended and as the post-fix code quoted in the same report does
// (s_pendingMessagesToExecute[lastIndex]). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/46494-layerzeroadapterexecutemessages-could-lead-to-irrecoverable.sol";

// Patch verification for finding 46494 (LayerZeroAdapter.executeMessages pops the wrong
// pending message). The control (token 2's message is lost on the original code) is the
// PoC's own test, test/46494-layerzeroadapterexecutemessages-could-lead-to-irrecoverable_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46494PatchTest is Test {
    address internal constant USER = address(0xBEEF);

    /// Same run, patched adapter: the first retry delivers token 2 (the message it pops), so
    /// the exploit's check that token 1 went first fails and the run reverts. Replaying the
    /// same calls step by step shows both NFTs are delivered and nothing stays locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Bridge bridge = e.bridge();
        LayerZeroAdapter adapter = e.adapter();

        vm.expectRevert(bytes("token 1 should be delivered"));
        e.run();

        // Same sequence as run(), call by call, on the same patched contracts.
        bridge.setDeliveriesEnabled(false);
        adapter.storeFailedMessage(USER, 1);
        adapter.storeFailedMessage(USER, 2);
        assertEq(adapter.getPendingMessagesToExecuteCount(), 2, "two pending");
        bridge.setDeliveriesEnabled(true);

        // First retry: runs and removes msg2; msg1 is still queued.
        adapter.executeMessages(1);
        assertTrue(bridge.delivered(2), "token 2 delivered by the first retry");
        assertFalse(adapter.lockedInBridge(2), "token 2 released");
        assertEq(adapter.getPendingMessagesToExecuteCount(), 1, "msg1 still pending");
        assertFalse(bridge.delivered(1), "token 1 not yet delivered");
        assertTrue(adapter.lockedInBridge(1), "token 1 still locked, but still queued");

        // Second retry: runs and removes msg1.
        adapter.executeMessages(1);
        assertEq(adapter.getPendingMessagesToExecuteCount(), 0, "queue empty");

        // No harm: both NFTs reached the user, none is left locked without a pending message.
        assertTrue(bridge.delivered(1), "token 1 delivered");
        assertTrue(bridge.delivered(2), "token 2 delivered");
        assertEq(bridge.ownerOf(1), USER, "user owns token 1");
        assertEq(bridge.ownerOf(2), USER, "user owns token 2");
        assertFalse(adapter.lockedInBridge(1), "token 1 released");
        assertFalse(adapter.lockedInBridge(2), "token 2 released");
        console2.log("patched: delivered(1), delivered(2), pending");
        console2.log(bridge.delivered(1), bridge.delivered(2), adapter.getPendingMessagesToExecuteCount());
    }

    /// Retries still work with any limit: a partial retry leaves exactly the messages it did
    /// not run in the queue, and a full retry delivers every message once.
    function test_patched_retriesDeliverEveryQueuedMessage() public {
        Bridge bridge = new Bridge();
        LayerZeroAdapter adapter = new LayerZeroAdapter(bridge);

        bridge.setDeliveriesEnabled(false);
        adapter.storeFailedMessage(USER, 1);
        adapter.storeFailedMessage(USER, 2);
        adapter.storeFailedMessage(USER, 3);
        bridge.setDeliveriesEnabled(true);

        // Partial retry of 2 out of 3: the two it ran are delivered and removed.
        adapter.executeMessages(2);
        assertEq(adapter.getPendingMessagesToExecuteCount(), 1, "one left");
        assertTrue(bridge.delivered(3) && bridge.delivered(2), "tokens 3 and 2 delivered");
        assertFalse(bridge.delivered(1), "token 1 not run yet");
        assertTrue(adapter.lockedInBridge(1), "token 1 locked and still queued");

        // A limit above the queue length runs what is left and stops.
        adapter.executeMessages(10);
        assertEq(adapter.getPendingMessagesToExecuteCount(), 0, "queue empty");
        for (uint256 id = 1; id <= 3; id++) {
            assertTrue(bridge.delivered(id), "delivered");
            assertEq(bridge.ownerOf(id), USER, "owner");
            assertFalse(adapter.lockedInBridge(id), "released");
        }

        // Nothing left to run: a further retry is a no-op.
        adapter.executeMessages(1);
        assertEq(adapter.getPendingMessagesToExecuteCount(), 0, "still empty");
    }
}
