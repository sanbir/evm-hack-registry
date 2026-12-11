// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GatewayBatcher.storeBottomUpMsgBatch()
// requires the cut batch to hold fewer than maxMsgsPerBottomUpBatch messages before every push,
// so a cut batch can never exceed the max that ensureValidCheckpoint enforces. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65091-h-04-an-attacker-can-overflow-the-count-of-messages-in-a-bot.sol";

// Patch verification for finding 65091 (Recall H-04, bottom-up batch message count overflow).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65091-h-04-an-attacker-can-overflow-the-count-of-messages-in-a-bot_exp.sol.
//
// Run offline: cd 65091-h-04-an-attacker-can-overflow-the-count-of-messages-in-a-bot_exp && forge test --offline -vv
contract Finding65091PatchTest is Test {
    function _msg(uint256 i) internal view returns (IpcEnvelope memory) {
        return IpcEnvelope({nonce: uint64(i), from: address(this), to: address(0xBEEF), value: 0});
    }

    /// Same Exploit, patched gateway: the 21st commit would cut a second full batch into the
    /// block.number batch that already holds 10, so the push reverts and the whole run is undone.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        GatewayBatcher gateway = exploit.gateway();

        vm.expectRevert(bytes("MaxMsgsPerBatchExceeded"));
        exploit.run();

        // No cut batch exists, let alone an overpopulated one.
        assertFalse(gateway.overpopulated(), "not overpopulated");
        assertEq(gateway.lastCutHeight(), 0, "no cut recorded");
        assertEq(gateway.cutBatchMsgCount(), 0, "no cut batch");
        console2.log("patched run() reverted; cut batch msgs:", gateway.cutBatchMsgCount());
    }

    /// The attack's commits one by one on the patched gateway: the first 20 go through, the 21st
    /// (the one that overpopulated the cut on the original code) reverts, and the cut batch keeps
    /// exactly maxMsgsPerBottomUpBatch messages, so a checkpoint carrying it is still valid.
    function test_patched_cutBatchStaysWithinMax() public {
        GatewayBatcher gateway = new GatewayBatcher();
        for (uint256 i; i < 20; i++) {
            gateway.commitBottomUpMsg(_msg(i));
        }
        vm.expectRevert(bytes("MaxMsgsPerBatchExceeded"));
        gateway.commitBottomUpMsg(_msg(20));

        uint256 cutCount = gateway.cutBatchMsgCount();
        assertEq(gateway.lastCutHeight(), block.number, "cut keyed by block.number");
        assertEq(cutCount, 10, "cut batch holds exactly the max");
        assertFalse(gateway.overpopulated(), "never overpopulated");
        gateway.ensureValidCheckpoint(cutCount); // does not revert: the checkpoint can be submitted
        console2.log("cut batch msgs after 20 commits + refused 21st:", cutCount);
    }

    /// Honest flow: a full next-epoch batch is still cut to block.number, and a commit that was
    /// refused in a block with a full cut goes through in the next block as a new, valid cut.
    function test_patched_commitsAndCutsStillWork() public {
        GatewayBatcher gateway = new GatewayBatcher();

        // 10 messages fill the next-epoch batch; no cut yet.
        for (uint256 i; i < 10; i++) {
            gateway.commitBottomUpMsg(_msg(i));
        }
        assertEq(gateway.lastCutHeight(), 0, "no cut below the max");

        // The 11th cuts the full batch into block.number.
        gateway.commitBottomUpMsg(_msg(10));
        assertEq(gateway.lastCutHeight(), block.number, "first cut at block.number");
        assertEq(gateway.cutBatchMsgCount(), 10, "first cut holds 10");

        // Refill the next-epoch batch to 10 in the same block.
        for (uint256 i = 11; i < 20; i++) {
            gateway.commitBottomUpMsg(_msg(i));
        }

        // Next block: the 21st message cuts a fresh batch of 10 at the new height.
        uint256 firstCut = block.number;
        vm.roll(firstCut + 1);
        gateway.commitBottomUpMsg(_msg(20));
        assertEq(gateway.lastCutHeight(), firstCut + 1, "second cut at the next block");
        assertEq(gateway.cutBatchMsgCount(), 10, "second cut holds 10");
        assertFalse(gateway.overpopulated(), "no batch over the max");
        gateway.ensureValidCheckpoint(gateway.cutBatchMsgCount());
    }
}
