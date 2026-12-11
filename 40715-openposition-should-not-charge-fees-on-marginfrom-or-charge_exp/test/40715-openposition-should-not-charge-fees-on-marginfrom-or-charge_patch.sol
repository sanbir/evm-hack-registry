// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OpenBook.openPosition computes
// the fee on cache.amountFromBorrowed only, as the Cantina recommendation asks. marginFrom,
// the user's own collateral, is no longer in the fee base. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/40715-openposition-should-not-charge-fees-on-marginfrom-or-charge.sol";

// Patch verification for finding 40715 (openPosition fees the user's own marginFrom).
// The control (the overcharge happens on the original code) is the PoC's own test,
// test/40715-openposition-should-not-charge-fees-on-marginfrom-or-charge_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40715PatchTest is Test {
    /// Same run, patched book: the 6000 marginFrom open is charged 0, so the exploit's
    /// check that it was charged 60 fails and the trader keeps all 6000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OpenBook book = e.book();
        FeeToken token = e.token();

        vm.expectRevert(bytes("6000 marginFrom is charged 60"));
        e.run();

        // The run was rolled back: the book took nothing.
        assertEq(token.balanceOf(address(book)), 0, "book holds no fee");
        assertEq(book.feesTaken(), 0, "no fee booked");

        // The same open, done directly by a trader holding 6000, is charged 0 and keeps 6000.
        address trader = makeAddr("trader");
        token.mint(trader, 6000);
        vm.startPrank(trader);
        token.approve(address(book), type(uint256).max);
        uint256 charged = book.openPosition(OpenParams({marginFrom: 6000, marginTo: 0}));
        vm.stopPrank();
        assertEq(charged, 0, "marginFrom is not fee-charged");
        assertEq(charged, book.fairFee(0), "charged == fair fee on a zero borrow");
        assertEq(token.balanceOf(trader), 6000, "trader keeps its 6000");
        assertEq(token.balanceOf(address(book)), 0, "book still holds 0");
        console2.log("patched fee on 6000 marginFrom", charged);
    }

    /// The patched book still opens positions on both paths, and the two ways of posting
    /// the same collateral now pay the same fee (the borrowed-only fee, 0 here).
    function test_patched_marginFromAndMarginToPaySameFee() public {
        FeeToken token = new FeeToken();
        OpenBook book = new OpenBook(token);
        assertEq(book.feeFactor(), 100, "fee factor unchanged");

        token.mint(address(this), 6000);
        token.approve(address(book), type(uint256).max);

        uint256 viaFrom = book.openPosition(OpenParams({marginFrom: 6000, marginTo: 0}));
        assertEq(book.lastFee(), viaFrom, "lastFee recorded");
        uint256 viaTo = book.openPosition(OpenParams({marginFrom: 0, marginTo: 2}));
        assertEq(book.lastMarginTo(), 2, "marginTo recorded");

        assertEq(viaFrom, viaTo, "both paths pay the same fee");
        assertEq(viaFrom, book.fairFee(0), "fee is the borrowed-only fee");
        assertEq(book.feesTaken(), 0, "nothing taken on a zero borrow");
        assertEq(token.balanceOf(address(this)), 6000, "user balance intact");
        // The borrowed-only formula is still live: 1% of a 6000 borrow is 60.
        assertEq(book.fairFee(6000), 60, "fee on borrowed principal");
        console2.log("fee via marginFrom", viaFrom);
        console2.log("fee via marginTo", viaTo);
    }
}
