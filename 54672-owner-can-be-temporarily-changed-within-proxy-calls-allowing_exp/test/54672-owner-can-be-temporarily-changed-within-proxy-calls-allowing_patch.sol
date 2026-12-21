// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy (patch/fix.diff): PRBProxy.owner is immutable, as in prb-proxy v4.
// The Exploit and the attack it runs are unchanged.
import "../patch/src/test/54672-owner-can-be-temporarily-changed-within-proxy-calls-allowing.sol";

// Patch verification for finding 54672 (mid-call owner swap in PRBProxy.execute).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/54672-owner-can-be-temporarily-changed-within-proxy-calls-allowing_exp.sol.
//
// Run offline, from this folder:
// forge test --offline -vv
contract ProxyOwnerSwapPatchTest is Test {
    uint256 internal constant REFUND = 1000e18;

    /// Same attack, patched proxy: the temporary owner cannot re-enter execute.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        assertEq(token.balanceOf(address(e.lockup())), REFUND, "setup: refund sits in the lockup");
        assertEq(token.balanceOf(address(e.treasury())), 0, "setup: treasury empty");
        assertEq(e.proxy().owner(), address(e.alice()), "setup: alice owns the proxy");

        vm.expectRevert(bytes("not owner"));
        e.run();

        assertEq(e.proxy().owner(), address(e.alice()), "owner unchanged");
        assertEq(token.balanceOf(address(e.lockup())), REFUND, "refund stays in the lockup");
        assertEq(token.balanceOf(address(e.treasury())), 0, "treasury not paid");
        assertEq(token.balanceOf(address(e.proxy())), 0, "proxy holds nothing");
        (,,, bool canceled) = e.lockup().streams(e.streamId());
        assertFalse(canceled, "stream not canceled");
    }

    /// The owner can still execute. A stranger cannot. Canceling the proxy's own
    /// stream pays the refund to the proxy, and the owner does not change.
    function test_patched_ownerExecuteStillCancelsOwnStream() public {
        Exploit e = new Exploit();
        PRBProxy proxy = e.proxy();
        MockToken token = e.token();
        uint256 streamId = e.streamId();

        assertEq(proxy.owner(), address(e.alice()), "owner is alice");
        // owner is not in storage; slot 0 is minGasReserve.
        assertEq(uint256(vm.load(address(proxy), bytes32(uint256(0)))), 5000, "slot 0 is minGasReserve");

        Recipient recipient = e.recipient();
        SablierLockup lockup = e.lockup();
        bytes memory data = abi.encodeCall(Recipient.cancel, (lockup, streamId));

        vm.expectRevert(bytes("not owner"));
        proxy.execute(address(recipient), data);
        (,,, bool canceledBefore) = lockup.streams(streamId);
        assertFalse(canceledBefore, "stranger did not cancel");

        e.alice().runExecute(proxy, address(recipient), data);

        assertEq(proxy.owner(), address(e.alice()), "owner stays alice");
        assertEq(uint256(vm.load(address(proxy), bytes32(uint256(0)))), 5000, "minGasReserve unchanged");
        assertEq(token.balanceOf(address(proxy)), REFUND, "refund paid to the proxy");
        assertEq(token.balanceOf(address(e.lockup())), 0, "lockup paid out");
        assertEq(token.balanceOf(address(e.treasury())), 0, "treasury empty");
        (address sender,,, bool canceled) = e.lockup().streams(streamId);
        assertEq(sender, address(proxy), "stream sender is the proxy");
        assertTrue(canceled, "stream canceled");
    }
}
