// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateAllPositionFromBalanceMargin
// passes the remaining reduceAmount, not the original amount, into
// updatePositionFromBalanceMargin, as the Sherlock H-4 recommendation asks. Everything else is
// byte-for-byte the vulnerable file (comments aside), including the Exploit and its run().
import {
    Exploit,
    USDC,
    PositionMarginProcess
} from "../patch/src/test/34766-h-4-updateallpositionfrombalancemargin-function-mistakenly-i.sol";

// Patch verification for finding 34766 (ELFI updateAllPositionFromBalanceMargin over-credits).
// The control (SOL is credited the full 1000 and 1500 is pulled on the original code) is the
// PoC's own test, test/34766-h-4-updateallpositionfrombalancemargin-function-mistakenly-i_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding34766PatchTest is Test {
    bytes32 internal constant ETH_KEY = bytes32(uint256(1));
    bytes32 internal constant SOL_KEY = bytes32(uint256(2));
    bytes32 internal constant CLOSED = bytes32(uint256(3));

    function _fromBalance(PositionMarginProcess book, bytes32 key) internal view returns (uint256 v) {
        (,,,,, v) = book.positions(key);
    }

    /// Same Exploit, same run(), patched book: SOL is credited only the 500 left after ETH,
    /// so the run's check that SOL was doubled fails and the whole run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PositionMarginProcess book = e.book();
        USDC usdc = e.usdc();

        vm.expectRevert(bytes("SOL was not doubled"));
        e.run();

        // Rolled back: no credit, nothing pulled, the book keeps its 1500 USDC.
        assertEq(usdc.balanceOf(address(book)), 1500e18, "book keeps 1500");
        assertEq(usdc.balanceOf(address(e)), 0, "account pulled nothing");
        assertEq(book.credited(), 0, "no credit recorded");

        // The same settlement on the patched book: ETH 500, SOL 500 (the remainder), pull 1000.
        book.updateAllPositionFromBalanceMargin(int256(1000e18), CLOSED);
        uint256 ethSize = _fromBalance(book, ETH_KEY);
        uint256 solSize = _fromBalance(book, SOL_KEY);
        assertEq(ethSize, 500e18, "ETH credited its 500 borrow");
        assertEq(solSize, 500e18, "SOL credited only the remaining 500");

        uint256 paid = book.pullCreditedMargin(address(this));
        assertEq(paid, 1000e18, "pays exactly the 1000 settlement");
        assertEq(usdc.balanceOf(address(book)), 500e18, "other liquidity stays");
        emit log_named_uint("patched SOL from-balance", solSize);
        emit log_named_uint("patched paid", paid);
    }

    /// Settlements still credit positions correctly on the patched book: credits accumulate
    /// across settlements (+= is kept), each is capped by the position's borrow, the closed
    /// position is skipped, and the credits never exceed the settlements.
    function test_patched_settlementsCreditRemainingBorrow() public {
        USDC usdc = new USDC();
        PositionMarginProcess book = new PositionMarginProcess(address(usdc));
        usdc.mint(address(book), 1500e18);
        book.addPosition(ETH_KEY, 500e18, 500e18);
        book.addPosition(SOL_KEY, 1000e18, 1000e18);

        // 300 settles: ETH takes all of it, the loop stops, SOL untouched.
        book.updateAllPositionFromBalanceMargin(int256(300e18), CLOSED);
        assertEq(_fromBalance(book, ETH_KEY), 300e18, "ETH 300");
        assertEq(_fromBalance(book, SOL_KEY), 0, "SOL 0");

        // 900 settles: ETH's remaining borrow is 200, then SOL gets the remaining 700.
        book.updateAllPositionFromBalanceMargin(int256(900e18), CLOSED);
        assertEq(_fromBalance(book, ETH_KEY), 500e18, "ETH 300 + 200, fully backed");
        assertEq(_fromBalance(book, SOL_KEY), 700e18, "SOL gets the 700 left");

        // 1000 settles, origin = SOL: SOL is skipped, ETH has no borrow left, nothing is credited.
        book.updateAllPositionFromBalanceMargin(int256(1000e18), SOL_KEY);
        assertEq(_fromBalance(book, ETH_KEY), 500e18, "ETH unchanged");
        assertEq(_fromBalance(book, SOL_KEY), 700e18, "origin skipped");

        // 1000 settles again: SOL's remaining borrow is 300, the other 700 stays uncredited.
        book.updateAllPositionFromBalanceMargin(int256(1000e18), CLOSED);
        assertEq(_fromBalance(book, SOL_KEY), 1000e18, "SOL 700 + 300, fully backed");

        uint256 paid = book.pullCreditedMargin(address(this));
        assertEq(paid, 1500e18, "credits = 300 + 900 + 300, never above the borrow");
        assertEq(usdc.balanceOf(address(this)), 1500e18, "paid out");
    }
}
