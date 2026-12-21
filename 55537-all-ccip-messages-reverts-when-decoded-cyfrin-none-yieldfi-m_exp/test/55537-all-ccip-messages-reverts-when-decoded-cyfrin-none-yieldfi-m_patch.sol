// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Codec decodes
// BridgeSendPayload.dstId as uint64, matching Chainlink's chain-selector width,
// the fix YieldFi shipped (commit 14fc17a) and Cyfrin verified. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/55537-all-ccip-messages-reverts-when-decoded-cyfrin-none-yieldfi-m.sol";

// Patch verification for finding 55537 (CCIP payload decoded with uint32 dstId).
// The control (every real selector reverts on the original code) is the PoC's own
// test, test/55537-all-ccip-messages-reverts-when-decoded-cyfrin-none-yieldfi-m_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55537PatchTest is Test {
    uint64 internal constant ETH_CCIP_SELECTOR = 5009297550715157269;

    function _inner(Exploit e, uint64 dstSelector) internal view returns (bytes memory) {
        return abi.encode(
            dstSelector, address(0xB0B), address(e.remoteToken()), uint256(100 ether), Constants.BRIDGE_SEND_HASH
        );
    }

    function _wire(Exploit e, uint64 dstSelector) internal view returns (bytes memory) {
        return abi.encode(_inner(e, dstSelector));
    }

    function _messageHash(bytes memory inner, uint64 sourceSelector, bytes memory data) internal pure returns (bytes32) {
        bytes32 messageId = keccak256(abi.encode(sourceSelector, data));
        return keccak256(abi.encode(inner, messageId));
    }

    /// Same run, patched Codec: the uint64 selector decodes, so the exploit's
    /// check that the message is un-processable fails. A fresh delivery of the
    /// same payload is then marked processed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BridgeCCIP dst = e.dstBridge();
        RouterDouble router = e.router();

        vm.expectRevert(bytes("harm: CCIP message should be un-processable"));
        e.run();

        // The run was rolled back: the destination never kept a processed flag.
        bytes memory inner = _inner(e, ETH_CCIP_SELECTOR);
        bytes memory data = _wire(e, ETH_CCIP_SELECTOR);
        bytes32 h = _messageHash(inner, ETH_CCIP_SELECTOR, data);
        assertFalse(dst.processedMessages(h), "rolled back");
        assertFalse(e.messageBricked(), "flag rolled back");

        // Harm does not happen: the same uint64-selector message is processed.
        router.deliver(dst, ETH_CCIP_SELECTOR, address(e), data);
        assertTrue(dst.processedMessages(h), "message processed");

        BridgeSendPayload memory p = Codec.decodeBridgeSendPayload(inner);
        assertEq(uint256(p.dstId), uint256(ETH_CCIP_SELECTOR), "full selector kept");
        assertEq(p.amount, 100 ether, "amount");
        console2.log("patched dstId");
        console2.log(uint256(p.dstId));
    }

    /// An honest inbound message with a real CCIP selector is decoded and
    /// processed; a uint32-range selector still works; a replay is rejected.
    function test_patched_uint64SelectorIsProcessed() public {
        Exploit e = new Exploit();
        BridgeCCIP dst = e.dstBridge();
        RouterDouble router = e.router();

        bytes memory inner = _inner(e, ETH_CCIP_SELECTOR);
        BridgeSendPayload memory p = Codec.decodeBridgeSendPayload(inner);
        assertEq(uint256(p.dstId), uint256(ETH_CCIP_SELECTOR), "ethereum selector");
        assertEq(p.to, address(0xB0B), "recipient");
        assertEq(p.token, address(e.remoteToken()), "token");
        assertEq(p.amount, 100 ether, "amount");
        assertEq(p.trxnType, Constants.BRIDGE_SEND_HASH, "type");

        bytes memory inRange = _inner(e, uint64(12345));
        BridgeSendPayload memory q = Codec.decodeBridgeSendPayload(inRange);
        assertEq(uint256(q.dstId), 12345, "in-range selector still decodes");

        bytes memory data = abi.encode(inner);
        router.deliver(dst, ETH_CCIP_SELECTOR, address(e), data);
        bytes32 h = _messageHash(inner, ETH_CCIP_SELECTOR, data);
        assertTrue(dst.processedMessages(h), "first delivery processed");

        vm.expectRevert(bytes("processed"));
        router.deliver(dst, ETH_CCIP_SELECTOR, address(e), data);
        assertTrue(dst.processedMessages(h), "replay left the flag set");
    }
}
