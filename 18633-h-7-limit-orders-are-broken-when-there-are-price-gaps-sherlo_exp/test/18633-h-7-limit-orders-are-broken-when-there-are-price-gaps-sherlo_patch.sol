// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LimitBook.executeStop() no longer
// requires the earlier print to be above the trigger. A long stop fires once the later print is
// at or below the trigger and fills at the trigger, as the report recommends. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/18633-h-7-limit-orders-are-broken-when-there-are-price-gaps-sherlo.sol";

// Patch verification for finding 18633 (GMX stop-loss reverts on a price gap).
// The control (the stop reverts on the original code) is the PoC's own test,
// test/18633-h-7-limit-orders-are-broken-when-there-are-price-gaps-sherlo_exp.sol.
//
// Run: cd 18633-h-7-limit-orders-are-broken-when-there-are-price-gaps-sherlo_exp && forge test --offline -vv
contract Finding18633PatchTest is Test {
    uint256 constant ENTRY = 2000 ether;
    uint256 constant TRIGGER = 1900 ether;
    uint256 constant SIZE = 10000 ether;
    uint256 constant COLLATERAL = 2000 ether;
    uint256 constant PRIMARY = 1700 ether;
    uint256 constant SECONDARY = 1600 ether;

    /// Same run, patched book. The gapped stop now fills, so the Exploit's own
    /// `try executeStop() { revert("gap filled"); }` fires and the run reverts. Then the
    /// same four steps (open, escrow, gapped oracle, execute) are replayed on the patched
    /// book without the Exploit's assertions: the stop closes the long at 1900 and pays 1500.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LimitBook book = e.book();
        CollateralToken token = e.token();
        address trader = address(e.trader());

        vm.expectRevert(bytes("gap filled"));
        e.run();

        // Same gap, same order, patched check.
        book.openLong(ENTRY, SIZE, COLLATERAL, TRIGGER, 100);
        token.mint(address(book), COLLATERAL);
        book.setOracle(PRIMARY, SECONDARY, 101, 102);
        book.executeStop();

        console2.log("filled", book.filled());
        console2.log("execution price", book.executionPrice());
        console2.log("paid", book.paid());
        console2.log("open size", book.sizeUsd());
        console2.log("trader balance", token.balanceOf(trader));
        console2.log("book balance", token.balanceOf(address(book)));

        assertTrue(book.filled(), "gapped stop fills");
        assertEq(book.executionPrice(), TRIGGER, "fills at the trigger, not the gapped 1600");
        assertEq(book.paid(), 1500 ether, "trader is paid 1500");
        assertEq(book.sizeUsd(), 0, "long closed");
        assertEq(book.collateral(), 0, "no collateral left posted");
        assertEq(token.balanceOf(trader), 1500 ether, "trader received 1500");
        assertEq(token.balanceOf(address(book)), 500 ether, "book keeps only the 500 stop loss");
    }

    /// A normal straddle (1950 then 1850) still fills at 1900 on the patched book.
    function test_patched_straddleStillFills() public {
        Exploit e = new Exploit();
        e.runStraddle();
        LimitBook book = e.book();

        assertTrue(book.filled(), "straddle fills");
        assertEq(book.executionPrice(), TRIGGER, "trigger price");
        assertEq(book.paid(), 1500 ether, "paid 1500");
        assertEq(book.sizeUsd(), 0, "closed");
        assertEq(e.token().balanceOf(address(e.trader())), 1500 ether, "trader");
        assertEq(e.token().balanceOf(address(book)), 500 ether, "book");
    }

    /// The stop still does not fire while the later print is above the trigger.
    function test_patched_stopNotReachedStillReverts() public {
        CollateralToken token = new CollateralToken();
        Trader trader = new Trader();
        LimitBook book = new LimitBook(token, address(trader));
        book.openLong(ENTRY, SIZE, COLLATERAL, TRIGGER, 100);
        token.mint(address(book), COLLATERAL);

        // Both prints above the stop.
        book.setOracle(1950 ether, 1920 ether, 101, 102);
        vm.expectRevert(
            abi.encodeWithSelector(OrderErrors.InvalidOrderPrices.selector, 1950 ether, 1920 ether, TRIGGER, false)
        );
        book.executeStop();

        // Dipped below and bounced back above before the later print.
        book.setOracle(1850 ether, 1950 ether, 101, 102);
        vm.expectRevert(
            abi.encodeWithSelector(OrderErrors.InvalidOrderPrices.selector, 1850 ether, 1950 ether, TRIGGER, false)
        );
        book.executeStop();

        assertFalse(book.filled(), "not filled");
        assertEq(book.sizeUsd(), SIZE, "long still open");
        assertEq(token.balanceOf(address(book)), COLLATERAL, "collateral untouched");
        assertEq(token.balanceOf(address(trader)), 0, "nothing paid");
    }
}
