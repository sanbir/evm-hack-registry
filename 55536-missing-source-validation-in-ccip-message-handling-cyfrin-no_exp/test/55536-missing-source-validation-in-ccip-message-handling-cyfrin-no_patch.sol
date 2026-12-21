// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _ccipReceive now
// requires allowedPeers[sourceChainSelector][sender], the check YieldFi shipped
// on BridgeCCIP (revert "!allowed"). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/55536-missing-source-validation-in-ccip-message-handling-cyfrin-no.sol";

// Patch verification for finding 55536 (missing CCIP source validation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55536-missing-source-validation-in-ccip-message-handling-cyfrin-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract MissingSourceValidationPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint64 internal constant TRUSTED_CHAIN = 1;
    address internal constant TRUSTED_PEER = address(0xBEEF);
    address internal constant RECIPIENT = address(0xA11CE);
    uint256 internal constant LOCKED_POOL = 1_000 ether;
    uint256 internal constant UNLOCK_AMOUNT = 250 ether;

    /// Same attack, patched BridgeCCIP: the untrusted delivery reverts, so the
    /// locked pool is not released.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        BridgeToken yToken = exploit.yToken();
        BridgeCCIP bridge = exploit.bridge();

        assertEq(yToken.balanceOf(ATTACKER), 0, "setup: attacker empty");
        assertEq(yToken.balanceOf(address(bridge)), LOCKED_POOL, "setup: pool locked");

        vm.expectRevert(bytes("!allowed"));
        exploit.run();

        assertEq(yToken.balanceOf(ATTACKER), 0, "attacker received nothing");
        assertEq(yToken.balanceOf(address(bridge)), LOCKED_POOL, "bridge pool intact");
    }

    /// A message from a registered peer still unlocks tokens to payload.to, and
    /// a sender that is not on that chain's allowlist is still rejected.
    function test_patched_trustedPeerUnlocksPool() public {
        RouterDouble router = new RouterDouble();
        BridgeToken yToken = new BridgeToken();
        BridgeCCIP bridge = new BridgeCCIP(address(router), address(yToken));
        yToken.mint(address(bridge), LOCKED_POOL);

        bridge.setAllowedPeers(TRUSTED_CHAIN, TRUSTED_PEER, true);
        assertTrue(bridge.allowedPeers(TRUSTED_CHAIN, TRUSTED_PEER), "peer registered");

        bytes memory inner = abi.encode(
            uint64(1), RECIPIENT, address(yToken), UNLOCK_AMOUNT, Constants.BRIDGE_SEND_HASH
        );
        bytes memory data = abi.encode(inner);

        router.deliver(bridge, TRUSTED_CHAIN, TRUSTED_PEER, data);

        assertEq(yToken.balanceOf(RECIPIENT), UNLOCK_AMOUNT, "trusted unlock paid recipient");
        assertEq(yToken.balanceOf(address(bridge)), LOCKED_POOL - UNLOCK_AMOUNT, "pool reduced by unlock");

        // Same chain, different sender: still rejected, remaining pool untouched.
        // A fresh payload so the processed-hash check does not fire first.
        bytes memory inner2 = abi.encode(
            uint64(1), RECIPIENT, address(yToken), UNLOCK_AMOUNT + 1, Constants.BRIDGE_SEND_HASH
        );
        vm.expectRevert(bytes("!allowed"));
        router.deliver(bridge, TRUSTED_CHAIN, address(0xBAD), abi.encode(inner2));
        assertEq(yToken.balanceOf(RECIPIENT), UNLOCK_AMOUNT, "rejected sender paid nothing extra");
        assertEq(yToken.balanceOf(address(bridge)), LOCKED_POOL - UNLOCK_AMOUNT, "pool unchanged after reject");
    }
}
