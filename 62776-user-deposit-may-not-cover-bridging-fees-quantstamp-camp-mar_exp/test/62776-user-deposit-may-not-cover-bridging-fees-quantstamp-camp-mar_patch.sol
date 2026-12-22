// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import {Exploit, FeeSink, CampBridge} from
    "../patch/src/test/62776-user-deposit-may-not-cover-bridging-fees-quantstamp-camp-mar.sol";

/// Patched CampBridge: bridgeOut requires msg.value to cover the principal plus the 10% bridge fee.
/// The control (original code) is the PoC's own test_exploit_fee_comes_out_of_the_next_deposit.
contract Finding62776PatchTest is Test {
    uint256 constant AMOUNT = 100 ether;
    uint256 constant FEE = 10 ether;

    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CampBridge bridge = e.bridge();
        uint256 before = address(this).balance;

        // Same attack: two principal-only deposits, then Alice's send. The first deposit now reverts.
        vm.expectRevert(bytes("principal plus fee"));
        e.run{value: 2 * AMOUNT}();

        assertEq(address(this).balance, before, "the 200 ETH never left the caller");
        assertEq(address(bridge).balance, 0, "nothing was escrowed without its fee");
        assertEq(address(e.feeSink()).balance, 0, "no fee was paid out of another deposit");
        assertEq(address(e.bob()).balance, 0, "Bob's contract holds nothing");
        assertEq(address(e.alice()).balance, 0, "Alice's contract holds nothing");
    }

    function test_patched_feePrepaidBothUsersBridge() public {
        FeeSink feeSink = new FeeSink();
        CampBridge bridge = new CampBridge(feeSink);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(alice, AMOUNT + FEE);
        vm.deal(bob, AMOUNT + FEE);

        vm.prank(alice);
        bridge.bridgeOut{value: AMOUNT + FEE}(AMOUNT);
        vm.prank(bob);
        bridge.bridgeOut{value: AMOUNT + FEE}(AMOUNT);
        assertEq(address(bridge).balance, 220 ether, "escrow holds both principals and both fees");

        bridge.send(0);
        bridge.send(1);

        assertEq(alice.balance, AMOUNT, "alice received 100");
        assertEq(bob.balance, AMOUNT, "bob received 100");
        assertEq(address(feeSink).balance, 2 * FEE, "each fee came from its own deposit");
        assertEq(address(bridge).balance, 0, "nothing stuck");
    }

    function test_patched_principalOnlyDepositRejected() public {
        FeeSink feeSink = new FeeSink();
        CampBridge bridge = new CampBridge(feeSink);
        vm.expectRevert(bytes("principal plus fee"));
        bridge.bridgeOut{value: AMOUNT}(AMOUNT);
        vm.expectRevert(bytes("principal plus fee"));
        bridge.bridgeOut{value: AMOUNT + FEE + 1}(AMOUNT);
        assertEq(address(bridge).balance, 0, "no partial deposit was accepted");
    }

    receive() external payable {}
}
