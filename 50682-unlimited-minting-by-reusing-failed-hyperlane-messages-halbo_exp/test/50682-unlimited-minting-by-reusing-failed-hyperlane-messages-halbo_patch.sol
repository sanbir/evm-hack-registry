// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): a successful
// DPrimeConnectorHyperlane.retry deletes failedMessages[_origin][_recipient][_nonce],
// the change DAM Finance shipped in commit cfc13a8. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo.sol";

/// A dPRIME stand-in whose mint always fails, to exercise retry's failure branch.
contract RevertingDPrime {
    function mint(address, uint256) external pure {
        revert("mint paused");
    }
}

// Patch verification for finding 50682 (failed Hyperlane message replayed by retry).
// The control (the replay mints twice on the original code) is the PoC's own test,
// test/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo_exp.sol.
//
// Run offline: forge test --offline -vv
contract FailedHyperlaneMessageReplayPatchTest is Test {
    /// Same attack, patched connector: the first retry consumes the message, the second
    /// mints nothing, so the exploit's check that it was replayed reverts the whole run.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        DPrime token = exploit.token();
        DPrimeConnectorHyperlane connector = exploit.connector();

        vm.expectRevert(bytes("failed message was not replayed"));
        exploit.run();

        // Rolled back: nothing minted.
        assertEq(token.balanceOf(address(exploit)), 0, "nothing minted");

        // The same sequence step by step (no revert at the end): one 100-unit failed
        // message pays out exactly 100, however many times it is retried.
        uint32 origin = exploit.ORIGIN();
        uint256 nonce = exploit.NONCE();
        address recipient = address(exploit);
        vm.prank(recipient);
        connector.recordFailedMessage(origin, recipient, nonce, 100);
        connector.retry(origin, recipient, nonce);
        assertEq(token.balanceOf(recipient), 100, "first retry mints");
        assertEq(connector.failedMessages(origin, recipient, nonce), 0, "message consumed");
        connector.retry(origin, recipient, nonce);
        connector.retry(origin, recipient, nonce);
        assertEq(token.balanceOf(recipient), 100, "replays mint nothing");
        console2.log("recipient dPRIME after 3 retries of one 100-unit message", token.balanceOf(recipient));
    }

    /// An honest retry still delivers the bridged amount once, and only consumes the
    /// message it was called for.
    function test_patched_retryDeliversOnceAndConsumesOnlyThatMessage() public {
        DPrime token = new DPrime();
        DPrimeConnectorHyperlane connector = new DPrimeConnectorHyperlane(token);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");

        connector.recordFailedMessage(1, alice, 1, 100);
        connector.recordFailedMessage(1, alice, 2, 40);
        connector.recordFailedMessage(2, bob, 1, 7);

        connector.retry(1, alice, 1);
        assertEq(token.balanceOf(alice), 100, "alice nonce 1 delivered");
        assertEq(connector.failedMessages(1, alice, 1), 0, "alice nonce 1 consumed");
        assertEq(connector.failedMessages(1, alice, 2), 40, "alice nonce 2 untouched");
        assertEq(connector.failedMessages(2, bob, 1), 7, "bob untouched");

        connector.retry(1, alice, 2);
        connector.retry(2, bob, 1);
        assertEq(token.balanceOf(alice), 140, "alice got both transfers once");
        assertEq(token.balanceOf(bob), 7, "bob delivered");
        assertEq(connector.failedMessages(1, alice, 2), 0, "alice nonce 2 consumed");
        assertEq(connector.failedMessages(2, bob, 1), 0, "bob consumed");
    }

    /// A retry whose mint fails keeps the message, so it can be retried later.
    function test_patched_failedRetryKeepsMessage() public {
        RevertingDPrime bad = new RevertingDPrime();
        DPrimeConnectorHyperlane connector = new DPrimeConnectorHyperlane(DPrime(address(bad)));
        address alice = makeAddr("alice");

        connector.recordFailedMessage(1, alice, 1, 100);
        vm.expectEmit(address(connector));
        emit DPrimeConnectorHyperlane.FailedTransferRemote(1, alice, 1, 100);
        connector.retry(1, alice, 1);
        assertEq(connector.failedMessages(1, alice, 1), 100, "message kept for a later retry");
    }
}
