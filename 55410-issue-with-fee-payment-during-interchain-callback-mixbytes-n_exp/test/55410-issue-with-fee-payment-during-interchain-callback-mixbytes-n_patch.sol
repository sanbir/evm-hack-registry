// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OracleRequestRecipient.handle()
// forwards msg.value into OracleTrigger.dispatch(), the one-line change MixBytes recommended
// and DIA shipped. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/55410-issue-with-fee-payment-during-interchain-callback-mixbytes-n.sol";

// Patch verification for finding 55410 (handle() drops the interchain fee).
// The control (the funded callback reverts on the original code) is the PoC's own test,
// test/55410-issue-with-fee-payment-during-interchain-callback-mixbytes-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55410PatchTest is Test {
    /// Same run, patched recipient: the funded callback dispatches the reply, so the
    /// exploit's assertion that the audited path must revert fails.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        uint256 fee = exploit.PROTOCOL_FEE();
        vm.deal(address(this), fee);

        vm.expectRevert(bytes("expected DoS: audited callback should revert"));
        exploit.run{value: fee}();

        // The run reverted, so the successful delivery was rolled back with it.
        assertEq(exploit.mailbox().dispatchCount(), 0, "delivery rolled back");
        assertFalse(exploit.dosConfirmed(), "DoS flag not set");
        assertEq(address(this).balance, fee, "fee returned with the revert");

        // The same funded delivery the exploit attempts now answers the request.
        exploit.deliver{value: fee}(address(exploit.buggy()));
        assertEq(exploit.mailbox().dispatchCount(), 1, "patched callback dispatched the reply");
        assertTrue(exploit.mailbox().latestDispatchedId() != bytes32(0), "reply message id produced");
    }

    /// An honest relayer that attaches the protocol fee gets a reply, and an
    /// underpaid delivery still reverts on the Mailbox fee check.
    function test_patched_fundedCallbackDispatchesReply() public {
        Exploit exploit = new Exploit();
        uint256 fee = exploit.PROTOCOL_FEE();
        vm.deal(address(this), fee);

        assertEq(exploit.mailbox().dispatchCount(), 0, "precondition");
        exploit.deliver{value: fee}(address(exploit.buggy()));
        assertEq(exploit.mailbox().dispatchCount(), 1, "funded callback dispatched");
        assertTrue(exploit.mailbox().latestDispatchedId() != bytes32(0), "reply message id produced");

        address recipient = address(exploit.buggy());
        vm.expectRevert(bytes("Insufficient fee paid"));
        exploit.deliver{value: 0}(recipient);
        assertEq(exploit.mailbox().dispatchCount(), 1, "underpay did not dispatch");
    }
}
