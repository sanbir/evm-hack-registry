// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FuroStream.cancelStream
// computes streamed shares first and sets senderBalance to depositedShares - streamed,
// the accounting Sushi shipped in furo PR 14 and kept in PR 16. Everything else is
// the vulnerable file, including Exploit and FuroStreamFixed.
import "../patch/src/test/19584-miscalculation-of-amount-returnable-to-sender-sigmaprime-non.sol";

// Patch verification for finding 19584 (cancelStream pays the sender withdrawn shares).
// The control (the overpayment happens on the original code) is the PoC's own test,
// test/19584-miscalculation-of-amount-returnable-to-sender-sigmaprime-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19584PatchTest is Test {
    /// Same run, patched stream: cancel pays 500, so the exploit's check for 900
    /// reverts and the 400 already withdrawn is not forwarded. Completing the same
    /// cancel without that check leaves the other depositor's 400 in the contract.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("sender paid 900"));
        e.run();

        assertEq(e.token().balanceOf(address(e.sink())), 0, "nothing stolen");
        assertEq(e.furo().senderBalancePaid(), 0, "cancel rolled back");
        assertEq(e.token().balanceOf(address(e.furo())), 0, "mint rolled back");
        assertEq(e.token().balanceOf(address(e)), 0, "sender got nothing");
        assertEq(e.otherShares(), 400 ether, "other book unchanged");

        uint256 endTime = block.timestamp * 2;
        e.furo().open(address(this), e.recipient(), 1_000 ether, 400 ether, 0, endTime);
        e.token().mint(address(e.furo()), 1_000 ether);
        e.furo().cancelStream();

        assertEq(e.furo().senderBalancePaid(), 500 ether, "fair sender");
        assertEq(e.furo().recipientBalancePaid(), 100 ether, "recipient net");
        assertEq(e.token().balanceOf(address(this)), 500 ether, "sender received 500");
        assertEq(e.token().balanceOf(e.recipient()), 100 ether, "recipient received 100");
        assertEq(e.token().balanceOf(address(e.furo())), 400 ether, "other depositor kept");
        assertEq(e.token().balanceOf(address(e.sink())), 0, "sink still empty");
        console2.log("patched senderBalancePaid");
        console2.log(e.furo().senderBalancePaid());
        console2.log("patched left in stream");
        console2.log(e.token().balanceOf(address(e.furo())));
    }

    /// An honest cancel still pays each side the right shares. With nothing withdrawn,
    /// halfway is 500/500 and the contract is empty. One quarter of the way, with 100
    /// already withdrawn, the sender gets 750, the recipient 150, and 100 stays put.
    function test_patched_cancelPaysUnstreamedShares() public {
        MockToken token = new MockToken();
        FuroStream stream = new FuroStream(address(token));
        Receiver recipient = new Receiver();
        address sender = address(0xB0B);
        uint256 endTime = block.timestamp * 2;

        stream.open(sender, address(recipient), 1_000 ether, 0, 0, endTime);
        token.mint(address(stream), 1_000 ether);
        stream.cancelStream();

        assertEq(stream.senderBalancePaid(), 500 ether, "no withdraw: sender");
        assertEq(stream.recipientBalancePaid(), 500 ether, "no withdraw: recipient");
        assertEq(token.balanceOf(sender), 500 ether, "sender balance");
        assertEq(token.balanceOf(address(recipient)), 500 ether, "recipient balance");
        assertEq(token.balanceOf(address(stream)), 0, "fully paid out");
        uint256 halfwaySender = stream.senderBalancePaid();

        MockToken token2 = new MockToken();
        FuroStream stream2 = new FuroStream(address(token2));
        Receiver recipient2 = new Receiver();
        // timestamp is 1, so duration 4 means one quarter has streamed: 250 of 1000.
        stream2.open(sender, address(recipient2), 1_000 ether, 100 ether, 0, 4);
        token2.mint(address(stream2), 1_000 ether);
        stream2.cancelStream();

        assertEq(stream2.senderBalancePaid(), 750 ether, "quarter: unstreamed");
        assertEq(stream2.recipientBalancePaid(), 150 ether, "quarter: 250 streamed minus 100 withdrawn");
        assertEq(token2.balanceOf(sender), 750 ether, "quarter sender");
        assertEq(token2.balanceOf(address(recipient2)), 150 ether, "quarter recipient");
        assertEq(token2.balanceOf(address(stream2)), 100 ether, "withdrawn shares not paid again");
        console2.log("honest halfway sender");
        console2.log(halfwaySender);
        console2.log("honest quarter sender");
        console2.log(stream2.senderBalancePaid());
    }
}
