// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DecentEthRouter._getCallParams
// requires _dstGasForCall >= MIN_DST_GAS_FOR_CALL (200_000), so the adapter gas it packs is
// never below 300_000 (GAS_FOR_RELAY + the floor). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay.sol";

// Patch verification for finding 30560 (Decent H-02, no minimum on _dstGasForCall).
// The control (the underfunded message STORES and blocks the channel on the original
// code) is the PoC's own test,
// test/30560-h-02-due-to-missing-checks-on-minimum-gas-passed-through-lay_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding30560PatchTest is Test {
    /// Same attack, patched router: the underfunded bridge reverts at the source, nothing
    /// reaches the endpoint, the path is never STORED and an honest message still lands.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockLzEndpoint endpoint = e.endpoint();
        DestinationApp destApp = e.destApp();
        DecentEthRouter router = e.router();

        vm.expectRevert(bytes("dst gas too low"));
        e.run();

        // The channel was never blocked: no message STORED, nothing delivered.
        assertFalse(endpoint.isBlocked(1, 2), "path not STORED");
        assertEq(endpoint.storedCount(), 0, "nothing stored");
        assertEq(endpoint.deliveredCount(), 0, "nothing delivered yet");
        assertEq(destApp.executions(), 0, "no execution yet");

        // The honest, well-funded follow-up message from the attack is delivered.
        assertTrue(router.bridgeWithPayload(uint64(200_000), bytes("honest")), "honest message delivered");
        assertFalse(endpoint.isBlocked(1, 2), "path still open");
        assertEq(endpoint.deliveredCount(), 1, "one delivery");
        assertEq(destApp.executions(), 1, "honest message executed");
    }

    /// The router still bridges: exactly the minimum (300_000 total gas) and more are
    /// delivered, one below the minimum reverts at the source and leaves the path open.
    function test_patched_bridgeAtMinimumGasStillWorks() public {
        MockLzEndpoint endpoint = new MockLzEndpoint();
        DestinationApp destApp = new DestinationApp();
        DecentEthRouter router = new DecentEthRouter(address(endpoint), address(destApp));
        assertEq(router.MIN_DST_GAS_FOR_CALL(), 200_000, "floor");

        assertTrue(router.bridgeWithPayload(uint64(200_000), bytes("at-min")), "at the floor: delivered");
        assertEq(destApp.executions(), 1, "executed at 300_000 total gas");

        vm.expectRevert(bytes("dst gas too low"));
        router.bridgeWithPayload(uint64(199_999), bytes("below-min"));
        assertFalse(endpoint.isBlocked(1, 2), "rejected at the source, path open");
        assertEq(endpoint.storedCount(), 0, "nothing stored");

        assertTrue(router.bridgeWithPayload(uint64(500_000), bytes("generous")), "more gas: delivered");
        assertEq(destApp.executions(), 2, "two executions");
        assertEq(endpoint.deliveredCount(), 2, "two deliveries");
    }
}
