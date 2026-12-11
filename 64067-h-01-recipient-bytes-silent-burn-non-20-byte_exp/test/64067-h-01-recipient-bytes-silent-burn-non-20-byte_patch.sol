// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokiBridge.transfer() accepts
// only a 20-byte recipient, the length the destination's onRecv() can decode, as Shieldify
// recommended. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/64067-h-01-recipient-bytes-silent-burn-non-20-byte.sol";

// Patch verification for finding 64067 (Toki Bridge: non-20-byte recipient silently burned).
// The control (the burn happens on the original code) is the PoC's own test,
// test/64067-h-01-recipient-bytes-silent-burn-non-20-byte_exp.sol.
//
// Run offline: forge test --offline -vv
contract RecipientBytesPatchTest is Test {
    /// Same attack, patched bridge: the four-byte recipient is rejected at the source,
    /// before anything is debited, so the user's 100 units are never burned.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        TokiBridge bridge = exploit.bridge();

        vm.expectRevert(bytes("recipient length"));
        exploit.run();

        // The whole run is rolled back: nothing was debited and nothing was lost.
        assertEq(bridge.sourceBalance(address(exploit)), 0, "seed rolled back with the run");
        assertEq(bridge.destinationBalance(address(exploit)), 0, "nothing credited");
        assertEq(exploit.lost(), 0, "no loss recorded");
        assertFalse(exploit.unrecoverable(), "no unrecoverable packet");

        // Without the rollback of seed(): a user holding 100 units keeps them.
        address user = makeAddr("user");
        bridge.seed(user, 100);
        vm.prank(user);
        vm.expectRevert(bytes("recipient length"));
        bridge.transfer(hex"deadbeef", 100);
        assertEq(bridge.sourceBalance(user), 100, "user keeps 100 source units");
    }

    /// Every other wrong length (empty, 19, 21, 32 bytes) is rejected the same way.
    function test_patched_rejectsEveryNon20ByteRecipient() public {
        TokiBridge bridge = new TokiBridge();
        bridge.seed(address(this), 100);
        uint256[4] memory lengths = [uint256(0), 19, 21, 32];
        for (uint256 i = 0; i < lengths.length; i++) {
            vm.expectRevert(bytes("recipient length"));
            bridge.transfer(new bytes(lengths[i]), 100);
        }
        assertEq(bridge.sourceBalance(address(this)), 100, "balance untouched");
    }

    /// The bridge still works: a transfer to a 20-byte address is debited at the source
    /// and credited to that address on the destination.
    function test_patched_twentyByteTransferStillDelivers() public {
        TokiBridge bridge = new TokiBridge();
        address recipient = makeAddr("recipient");
        bridge.seed(address(this), 100);

        bytes memory to = abi.encodePacked(recipient);
        assertEq(to.length, 20);
        bridge.transfer(to, 100);
        assertEq(bridge.sourceBalance(address(this)), 0, "source debited");

        assertTrue(bridge.onRecv(to, 100, address(this)), "destination decodes the address");
        assertEq(bridge.destinationBalance(recipient), 100, "recipient credited 100");
    }
}
