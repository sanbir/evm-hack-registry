// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Margin.update reads the
// consumed amount (initialMarginInUsdFromBalance * initialMargin / initialMarginInUsd)
// before it sets the from-balance to 0, the reorder the Sherlock finding recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/34767-h-5-updatepositionfrombalancemargin-function-returns-0-if-am.sol";

// Patch verification for finding 34767 (ELFi updatePositionFromBalanceMargin returns 0).
// The control (WETH wiped to 0 and 30 borrowed on the original code) is the PoC's own test,
// test/34767-h-5-updatepositionfrombalancemargin-function-returns-0-if-am_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding34767PatchTest is Test {
    /// Same run, patched book: SOL consumes its 50, WETH keeps 30, nothing is borrowed,
    /// so the exploit's check that the change was read as 0 fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        Margin book = e.book();

        vm.expectRevert(bytes("zero change"));
        e.run();

        // The run was rolled back: nothing borrowed, the account received nothing.
        assertEq(token.balanceOf(address(e)), 0, "account got nothing");
        assertEq(book.borrowed(), 0, "no borrow booked");

        // The same -110 update on the same book now leaves WETH at 30 and borrows 0.
        token.mint(address(book), 30 ether);
        book.update(-110 ether);
        (,, uint256 solFrom) = book.positions(0);
        (,, uint256 wethFrom) = book.positions(1);
        assertEq(solFrom, 0, "SOL from-balance consumed");
        assertEq(wethFrom, 30 ether, "WETH keeps 30");
        assertEq(book.wethLeft(), 30 ether, "wethLeft 30");
        assertEq(book.lastChange(), 60 ether, "WETH absorbs the remaining 60");

        book.borrowShortfall();
        assertEq(book.borrowed(), 0, "nothing borrowed");
        assertEq(token.balanceOf(address(this)), 0, "caller got nothing");
        assertEq(token.balanceOf(address(book)), 30 ether, "book keeps its 30");
        console2.log("patched weth left", book.wethLeft());
        console2.log("patched borrowed", book.borrowed());
    }

    /// The patched update matches the fair accounting for several changes, including
    /// the zeroing branch on both positions and a pure partial decrease.
    function test_patched_updateMatchesFairAccounting() public {
        int256[4] memory amounts = [int256(-110 ether), int256(-30 ether), int256(-140 ether), int256(-200 ether)];
        Asset token = new Asset();
        for (uint256 k = 0; k < amounts.length; k++) {
            Margin patched = new Margin(token);
            Margin fair = new Margin(token);
            patched.update(amounts[k]);
            fair.updateFair(amounts[k]);
            for (uint256 i = 0; i < 2; i++) {
                (,, uint256 p) = patched.positions(i);
                (,, uint256 f) = fair.positions(i);
                assertEq(p, f, "same from-balance as the fair update");
            }
            assertEq(patched.lastChange(), fair.lastChange(), "same last change");
            assertEq(patched.wethLeft(), fair.wethLeft(), "same weth left");
        }

        // Spot values: -30 only touches SOL (50 -> 20); -140 consumes SOL's 50 and leaves WETH 0;
        // -200 zeroes both and the last change is WETH's 90.
        Margin m = new Margin(token);
        m.update(-30 ether);
        (,, uint256 sol) = m.positions(0);
        (,, uint256 weth) = m.positions(1);
        assertEq(sol, 20 ether, "SOL 50 - 30");
        assertEq(weth, 90 ether, "WETH untouched");

        m = new Margin(token);
        m.update(-200 ether);
        assertEq(m.lastChange(), 90 ether, "WETH consumed its full 90");
        assertEq(m.wethLeft(), 0, "WETH 0 only when the loss exceeds both balances");
    }
}
