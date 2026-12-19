// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): liquidate() adds each
// position's signed upnl to one settlement, and withdraw() applies that net, capping
// a net loss at the allocated balance and leaving any unpaid remainder there. The
// Exploit is the same run, so it reverts on require(deducted == 0) once the loss is booked.
import {Cash26347, Exploit, PartyBBook26347} from "../patch/src/test/26347-h-2-liquidatepositionspartya-limits-partyb-loss-to-partyb-al.sol";

// Patch verification for finding 26347 (per-position cap in liquidatePositionsPartyA).
// The control (partyB withdraws 1000 on the original code) is the PoC's own test,
// test/26347-h-2-liquidatepositionspartya-limits-partyb-loss-to-partyb-al_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding26347PatchTest is Test {
    /// Same run, patched book: the 960 loss is booked, so the run's check that it
    /// deducted 0 reverts and the 1000 withdrawal does not stick.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("deducted"));
        e.run();

        assertEq(e.pulled(), 0, "nothing pulled");
        assertEq(e.deducted(), 0, "rolled back");
        assertEq(e.leftForOthers(), 0, "no residual");
        assertEq(address(e.cash()), address(0), "book not kept");
        assertEq(address(e.book()), address(0), "no book");

        // A withdraw between the two positions must not forgive the unpaid loss.
        Cash26347 cash = new Cash26347();
        PartyBBook26347 book = new PartyBBook26347(cash);
        cash.mint(address(book), 1000 ether);
        book.liquidate(-int256(960 ether));
        uint256 firstPaid = book.withdraw(address(this));
        assertEq(firstPaid, 0, "first withdraw pays 0");
        assertEq(book.settlement(), -int256(960 ether), "unpaid loss remains");
        assertEq(cash.balanceOf(address(book)), 1000 ether, "book still holds the reserve");
        assertEq(cash.balanceOf(address(this)), 0, "attacker received nothing yet");

        book.liquidate(int256(1000 ether));
        assertEq(book.settlement(), int256(40 ether), "later profit nets the remainder");
        uint256 secondPaid = book.withdraw(address(this));
        assertEq(secondPaid, 40 ether, "later withdraw is not the full 1000");
        assertEq(cash.balanceOf(address(book)), 960 ether, "book is not emptied");
        assertEq(cash.balanceOf(address(this)), 40 ether, "live balance is the fair net");
        assertEq(book.settlement(), 0, "positive net clears settlement");

        console2.log("patched pulled");
        console2.log(e.pulled());
        console2.log("between paid");
        console2.log(firstPaid);
        console2.log(secondPaid);
    }

    /// Loss then profit, and profit then loss, both pay the fair 40 and leave 960.
    /// A profit on its own is paid in full.
    function test_patched_netSettlementPaysFairBalance() public {
        (uint256 paid, uint256 kept) = _lossThenProfit();
        assertEq(paid, 40 ether, "loss then profit");
        assertEq(kept, 960 ether, "others kept");

        Cash26347 cash = new Cash26347();
        PartyBBook26347 book = new PartyBBook26347(cash);
        cash.mint(address(book), 1000 ether);
        book.liquidate(int256(1000 ether));
        book.liquidate(-int256(960 ether));
        assertEq(book.settlement(), int256(40 ether), "same net either order");
        uint256 paidFirst = book.withdraw(address(this));
        assertEq(paidFirst, 40 ether, "profit then loss");
        assertEq(cash.balanceOf(address(book)), 960 ether, "others kept again");

        Cash26347 profitCash = new Cash26347();
        PartyBBook26347 profitBook = new PartyBBook26347(profitCash);
        profitCash.mint(address(profitBook), 1000 ether);
        profitBook.liquidate(int256(1000 ether));
        assertEq(profitBook.withdraw(address(this)), 1000 ether, "profit paid in full");
        assertEq(profitCash.balanceOf(address(profitBook)), 0, "profit book empty");

        console2.log("fair paid");
        console2.log(paid);
        console2.log("kept");
        console2.log(kept);
        console2.log("profit then loss");
        console2.log(paidFirst);
    }

    /// A net loss is still capped by the allocated balance. Against 0, nothing is
    /// paid. Against a 100 credit, only 100 of a 250 loss is deducted.
    function test_patched_netLossCappedAtAllocatedBalance() public {
        Cash26347 cash = new Cash26347();
        PartyBBook26347 book = new PartyBBook26347(cash);
        cash.mint(address(book), 1000 ether);
        book.liquidate(-int256(960 ether));
        assertEq(book.settlement(), -int256(960 ether), "loss pending");
        assertEq(book.withdraw(address(this)), 0, "zero balance caps the loss");
        assertEq(book.settlement(), -int256(960 ether), "unpaid loss remains");
        assertEq(cash.balanceOf(address(book)), 1000 ether, "reserve stays");
        assertEq(book.lastDeducted(), 0, "deducted nothing");
        assertEq(cash.balanceOf(address(this)), 0, "attacker received nothing");

        Cash26347 seeded = new Cash26347();
        PartyBBook26347 seededBook = new PartyBBook26347(seeded);
        seeded.mint(address(seededBook), 1000 ether);
        seededBook.liquidateNet(0, int256(100 ether));
        seededBook.liquidate(-int256(250 ether));
        assertEq(seededBook.withdraw(address(this)), 0, "cap wipes the credit and pays 0");
        assertEq(seededBook.allocated(), 0, "allocated consumed");
        assertEq(seededBook.settlement(), -int256(150 ether), "unpaid remainder stays");
        assertEq(seededBook.lastDeducted(), 100 ether, "only the allocated balance");
        assertEq(seeded.balanceOf(address(seededBook)), 1000 ether, "seeded reserve stays");

        console2.log("capped deducted");
        console2.log(seededBook.lastDeducted());
    }

    function _lossThenProfit() internal returns (uint256 paid, uint256 kept) {
        Cash26347 cash = new Cash26347();
        PartyBBook26347 book = new PartyBBook26347(cash);
        cash.mint(address(book), 1000 ether);

        book.liquidate(-int256(960 ether));
        assertEq(book.lastDeducted(), 960 ether, "full loss booked");
        assertEq(book.allocated(), 0, "not applied yet");
        assertEq(book.settlement(), -int256(960 ether), "loss in the settlement");

        book.liquidate(int256(1000 ether));
        assertEq(book.settlement(), int256(40 ether), "net 40");
        assertEq(book.allocated(), 0, "profit waits for withdraw");

        paid = book.withdraw(address(this));
        kept = cash.balanceOf(address(book));
        assertEq(book.settlement(), 0, "settlement cleared");
        assertEq(cash.balanceOf(address(this)), paid, "received the fair net");
    }
}
