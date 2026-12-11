// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossMsgExecutor.functionCallWithValue
// calls the recipient through ExcessivelySafeCall and copies at most MAX_MEMORY_SIZE (128) bytes of
// returndata, the fix IPC shipped in consensus-shipyard/ipc#1343. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65096-h-09-cross-msg-recipient-can-block-checkpoint-submission-cod.sol";

// Patch verification for finding 65096 (Recall H-09, gas-bomb returndata blocks checkpoint submission).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65096-h-09-cross-msg-recipient-can-block-checkpoint-submission-cod_exp.sol.
//
// Run offline: forge test --offline -vv
contract CrossMsgGasBombPatchTest is Test {
    /// Same attack, patched executor: the 48 KiB return is no longer copied, the bomb message
    /// executes under the same 60k stipend, so the checkpoint is not blocked and the PoC's own
    /// harm check `require(blocked, ...)` reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e), 100 ether);
        CrossMsgExecutor executor = e.executor();
        GasBombRecipient bomb = e.bomb();
        assertEq(bomb.bombBytes(), 48 * 1024, "setup: 48 KiB bomb");

        vm.expectRevert(bytes("checkpoint must be blocked by gas bomb"));
        e.run();

        // Replay the attack step directly: the batch with the bomb recipient goes through under
        // the same gas stipend instead of reverting the whole checkpoint.
        address[] memory honestBatch = new address[](1);
        honestBatch[0] = address(e.honest());
        executor.submitCheckpointAndExecute(honestBatch, hex"c0ffee", e.CHECKPOINT_GAS());
        address[] memory badBatch = new address[](1);
        badBatch[0] = address(bomb);
        executor.submitCheckpointAndExecute(badBatch, hex"dead", e.CHECKPOINT_GAS());

        assertEq(executor.executed(), 2, "honest and bomb message both executed");
        assertEq(executor.lastRetLength(), 128, "bomb returndata capped at MAX_MEMORY_SIZE");
    }

    /// Honest messages still execute and keep their full (small) return data; a checkpoint batch
    /// that mixes a bomb recipient with honest ones is applied in full under the stipend.
    function test_patched_checkpointBatchStillExecutes() public {
        CrossMsgExecutor executor = new CrossMsgExecutor();
        HonestRecipient honest = new HonestRecipient();
        GasBombRecipient bomb = new GasBombRecipient(48 * 1024);

        (bool ok, bytes memory ret) = executor.executeCrossMsg(address(honest), hex"c0ffee");
        assertTrue(ok, "honest call succeeds");
        assertEq(ret.length, 96, "small returndata copied in full");
        assertEq(abi.decode(ret, (bytes)), hex"01", "handleIpcMessage result intact");

        address[] memory batch = new address[](3);
        batch[0] = address(honest);
        batch[1] = address(bomb);
        batch[2] = address(honest);
        executor.submitCheckpointAndExecute(batch, hex"c0ffee", 60_000);
        assertEq(executor.executed(), 4, "every message in the batch executed");
        assertEq(executor.lastRetLength(), 96, "last honest result copied in full");

        // A recipient without code is still rejected, as before.
        vm.expectRevert(bytes("InvalidSubnetActor"));
        executor.functionCallWithValue(address(0xBEEF), hex"", 0);
    }
}
