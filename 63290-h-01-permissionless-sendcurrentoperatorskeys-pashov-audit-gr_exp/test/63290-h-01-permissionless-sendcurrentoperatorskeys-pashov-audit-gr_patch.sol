// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Middleware.sendCurrentOperatorsKeys()
// sends at most one operator-keys message per MIN_INTERVAL_TO_SEND_OPERATOR_KEYS (50) blocks and
// returns early (empty keys, no message) inside that window, the rate limit Tanssi shipped for
// this finding. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/63290-h-01-permissionless-sendcurrentoperatorskeys-pashov-audit-gr.sol";

// Patch verification for finding 63290 (permissionless, fee-less sendCurrentOperatorsKeys()).
// The control (the spam goes through on the original code) is the PoC's own test,
// test/63290-h-01-permissionless-sendcurrentoperatorskeys-pashov-audit-gr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63290PatchTest is Test {
    address internal constant SINK = address(uint160(0xD00D));
    // The block the EVM Playground replays the PoC at (bundle block 0x1181d03).
    uint256 internal constant PLAYGROUND_BLOCK = 18_357_507;

    /// Same attack, patched Middleware: only the first of the 100 calls in the block sends a
    /// message, the other 99 return early, so the exploit's own check that the channel nonce
    /// grew by 100 fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        vm.roll(PLAYGROUND_BLOCK);
        Exploit e = new Exploit();
        Gateway gateway = e.gateway();
        MiniToken marker = e.marker();
        Middleware mw = e.vuln();

        vm.expectRevert(bytes("outbound nonce not inflated by spam"));
        e.run();

        // The run was rolled back: no outbound message, no grief units.
        assertEq(gateway.outboundNonce(), 0, "channel nonce untouched");
        assertEq(marker.balanceOf(SINK), 0, "no grief units at sink");
        assertEq(e.messagesForced(), 0, "exploit state rolled back");

        // The same 100-call spam loop, without the exploit's final check: only one
        // message leaves per 50-block window, whoever calls.
        uint256 sent;
        for (uint256 i = 0; i < 100; i++) {
            if (mw.sendCurrentOperatorsKeys().length != 0) sent++;
        }
        emit log_named_uint("messages sent by 100 calls in one block", sent);
        emit log_named_uint("outbound nonce after 100 calls", gateway.outboundNonce());
        assertEq(sent, 1, "one message per window");
        assertEq(gateway.outboundNonce(), 1, "nonce +1, not +100");
        assertEq(marker.balanceOf(SINK), 1e18, "one unit, not 100");
    }

    /// The function still works for honest callers: it sends the current operator keys once
    /// per 50 blocks, answers early (no message) inside the window, and sends again after it.
    function test_patched_sendsKeysOncePerInterval() public {
        vm.roll(1_000);
        Exploit e = new Exploit(); // only used as a deployer of the three contracts
        Gateway gateway = e.gateway();
        Middleware mw = e.vuln();
        assertEq(mw.MIN_INTERVAL_TO_SEND_OPERATOR_KEYS(), 50, "interval");

        bytes32[] memory keys = mw.sendCurrentOperatorsKeys();
        assertEq(keys.length, 3, "first call sends the 3 operator keys");
        assertEq(keys[0], bytes32(uint256(0xA11CE)), "key 0");
        assertEq(gateway.outboundNonce(), 1, "one message");

        vm.roll(1_000 + 49);
        assertEq(mw.sendCurrentOperatorsKeys().length, 0, "49 blocks later: still in the window");
        assertEq(gateway.outboundNonce(), 1, "no extra message");

        vm.roll(1_000 + 50);
        keys = mw.sendCurrentOperatorsKeys();
        assertEq(keys.length, 3, "50 blocks later: sends again");
        assertEq(gateway.outboundNonce(), 2, "second message");
    }

    /// The Gateway guard is unchanged: only the Middleware may push operator data.
    function test_patched_gatewayStillMiddlewareOnly() public {
        vm.roll(PLAYGROUND_BLOCK);
        Exploit e = new Exploit();
        Gateway gateway = e.gateway();
        bytes32[] memory data = new bytes32[](1);
        vm.expectRevert(Gateway.Gateway__NotMiddleware.selector);
        gateway.sendOperatorsData(data, 5);
        assertEq(gateway.outboundNonce(), 0, "no message");
    }
}
