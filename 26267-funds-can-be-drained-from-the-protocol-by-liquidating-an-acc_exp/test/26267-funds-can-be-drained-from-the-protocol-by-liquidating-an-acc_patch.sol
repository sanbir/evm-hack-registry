// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): submitTransfer
// risk-checks the sender before acceptData, and bid risk-checks the bidder
// after the position moves. Everything else is the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/26267-funds-can-be-drained-from-the-protocol-by-liquidating-an-acc.sol";

contract RecordingHook26267 {
    address public account;
    uint256 public calls;

    function acceptData(address a) external {
        account = a;
        calls += 1;
    }
}

// Patch verification for finding 26267 (manager callback before the sender check,
// and a liquidation bid with no check on the bidder).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/26267-funds-can-be-drained-from-the-protocol-by-liquidating-an-acc_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding26267PatchTest is Test {
    /// Same gift the exploit submits. The sender check reverts first, the callback
    /// does not run, and the victim still withdraws the 1000 cash.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        uint256 n = e.N();

        Cash26267 cash = new Cash26267();
        LyraBook26267 book = new LyraBook26267(cash, true);
        cash.mint(address(book), n);
        book.credit(e.VICTIM(), n);
        book.setHook(address(e));

        address alice = e.ALICE();
        vm.expectRevert(bytes("insolvent"));
        book.submitTransfer(alice, address(e), n);

        assertEq(book.net(e.ALICE()), 0, "alice");
        assertEq(book.net(address(e)), 0, "bob");
        assertEq(book.net(e.CYNTHIA()), 0, "cynthia");
        assertEq(book.net(e.VICTIM()), int256(n), "victim credit");
        assertEq(cash.balanceOf(address(book)), n, "reserve");
        assertFalse(e.hooked(), "hook did not finish");
        assertEq(book.withdraw(e.VICTIM()), n, "victim paid");
        assertEq(cash.balanceOf(e.VICTIM()), n, "victim cash");
        assertEq(cash.balanceOf(address(e)), 0, "attacker cash");
        assertEq(cash.balanceOf(address(book)), 0, "reserve paid to victim");

        vm.expectRevert(bytes("insolvent"));
        e.run();
        assertEq(address(e.cash()), address(0), "run rolled back");
        assertEq(e.bobPulled(), 0, "nothing pulled");
        assertFalse(e.hooked(), "hook flag clear");

        console2.log("victim paid");
        console2.log(n);
        console2.log("attacker cash");
        console2.log(cash.balanceOf(address(e)));
    }

    /// A solvent transfer still credits the recipient, calls the hook after the
    /// check, and both sides withdraw. A solvent bid moves a positive position.
    /// A bidder who would be left negative is rejected.
    function test_patched_solventTransferAndBid() public {
        Cash26267 cash = new Cash26267();
        LyraBook26267 book = new LyraBook26267(cash, true);
        RecordingHook26267 hook = new RecordingHook26267();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        address cynthia = address(0xC174);

        cash.mint(address(book), 1000 ether);
        book.credit(alice, 1000 ether);
        book.setHook(address(hook));

        book.submitTransfer(alice, bob, 400 ether);
        assertEq(hook.calls(), 1, "hook after the check");
        assertEq(hook.account(), alice, "hook saw alice");
        assertEq(book.net(alice), 600 ether, "alice left");
        assertEq(book.net(bob), 400 ether, "bob credited");

        vm.expectCall(address(hook), abi.encodeWithSignature("acceptData(address)", alice), 0);
        vm.expectRevert(bytes("insolvent"));
        book.submitTransfer(alice, bob, 601 ether);
        assertEq(hook.calls(), 1, "failed gift did not stick");
        assertEq(book.net(alice), 600 ether, "alice still");
        assertEq(book.net(bob), 400 ether, "bob still");

        assertEq(book.withdraw(alice), 600 ether, "alice paid");
        assertEq(book.withdraw(bob), 400 ether, "bob paid");
        assertEq(cash.balanceOf(alice), 600 ether, "alice cash");
        assertEq(cash.balanceOf(bob), 400 ether, "bob cash");
        assertEq(cash.balanceOf(address(book)), 0, "book empty");

        cash.mint(address(book), 700 ether);
        book.credit(alice, 600 ether);
        book.credit(cynthia, 100 ether);
        book.bid(alice, cynthia);
        assertEq(book.net(alice), 0, "alice flat");
        assertEq(book.net(cynthia), 700 ether, "cynthia took it");
        assertEq(book.withdraw(cynthia), 700 ether, "cynthia paid");
        assertEq(cash.balanceOf(cynthia), 700 ether, "cynthia cash");

        // net is slot 2 (cash + hookBeforeCheck pack into slot 0, hook is slot 1).
        bytes32 slot = keccak256(abi.encode(alice, uint256(2)));
        vm.store(address(book), slot, bytes32(uint256(int256(-1000 ether))));
        assertEq(book.net(alice), -1000 ether, "stored deficit");
        assertEq(book.net(cynthia), 0, "cynthia empty");
        vm.expectRevert(bytes("insolvent"));
        book.bid(alice, cynthia);
        assertEq(book.net(alice), -1000 ether, "deficit stays");
        assertEq(book.net(cynthia), 0, "cynthia not assigned");

        book.credit(cynthia, 1000 ether);
        book.bid(alice, cynthia);
        assertEq(book.net(alice), 0, "deficit cleared");
        assertEq(book.net(cynthia), 0, "cynthia flat");

        console2.log("alice paid");
        console2.log(uint256(600 ether));
        console2.log("bob paid");
        console2.log(uint256(400 ether));
        console2.log("cynthia paid");
        console2.log(uint256(700 ether));
    }
}
