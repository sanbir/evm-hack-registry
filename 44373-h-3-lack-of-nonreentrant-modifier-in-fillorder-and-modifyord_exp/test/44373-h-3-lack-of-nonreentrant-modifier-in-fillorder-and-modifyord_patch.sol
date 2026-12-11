// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OrderBook.fill() and
// OrderBook.modify() carry a nonReentrant guard, the fix Oku shipped for OracleLess
// fillOrder()/modifyOrder() (gfx-labs/oku-custom-order-types commit e713905). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord.sol";

/// Records what happens when the fill callback tries to re-enter modify(), instead of
/// letting the revert bubble up, so the test can show the guard's own revert.
contract ReenterProbe {
    OrderBook public book;
    bytes public modifyRevert;
    bool public modifyAttempted;

    constructor(OrderBook b) {
        book = b;
    }

    function attack() external {
        modifyAttempted = true;
        try book.modify() {} catch (bytes memory reason) {
            modifyRevert = reason;
        }
    }
}

/// An honest fill target: the order is executed, nothing re-enters.
contract HonestTarget {
    uint256 public calls;

    function attack() external {
        calls++;
    }
}

// Patch verification for finding 44373 (no nonReentrant on fillOrder()/modifyOrder()).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44373-h-3-lack-of-nonreentrant-modifier-in-fillorder-and-modifyord_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44373PatchTest is Test {
    /// Same attack, patched OrderBook: the re-entrant modify() inside fill() reverts,
    /// fill() fails with "target" and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("target"));
        e.run();
        assertFalse(e.harmed(), "exploit not marked harmed");

        // The same book + callback the exploit builds: nothing can be stolen.
        OrderBook book = new OrderBook();
        ReenterTarget target = new ReenterTarget(book);
        vm.expectRevert(bytes("target"));
        book.fill(address(target));
        assertEq(book.stolen(), 0, "nothing stolen");
        assertEq(book.orderAmount(), 100, "order keeps its 100");

        // The re-entry itself is what the guard rejects.
        OrderBook book2 = new OrderBook();
        ReenterProbe probe = new ReenterProbe(book2);
        book2.fill(address(probe));
        assertTrue(probe.modifyAttempted(), "callback tried to re-enter");
        assertEq(
            probe.modifyRevert(),
            abi.encodeWithSelector(OrderBook.ReentrancyGuardReentrantCall.selector),
            "modify() inside fill() reverts with ReentrancyGuardReentrantCall"
        );
        assertEq(book2.stolen(), 0, "re-entrant modify credited nothing");
        assertEq(book2.orderAmount(), 0, "fill itself completed");
        console2.log("stolen after blocked re-entry", book2.stolen());
    }

    /// Honest users are unaffected: a fill whose target does not re-enter completes,
    /// modify() works outside a fill, and the lock is released after every call.
    function test_patched_fillAndModifyStillWork() public {
        OrderBook book = new OrderBook();
        HonestTarget t = new HonestTarget();
        book.fill(address(t));
        assertEq(t.calls(), 1, "target executed once");
        assertEq(book.orderAmount(), 0, "order filled");
        assertEq(book.stolen(), 0, "nothing credited by the fill");
        // the lock was released: a second fill and a modify both go through
        book.fill(address(t));
        assertEq(t.calls(), 2, "second fill executed");
        book.modify();

        OrderBook book2 = new OrderBook();
        book2.modify();
        assertEq(book2.stolen(), 100, "modify credits the order amount");
        assertEq(book2.orderAmount(), 0, "order amount moved");
        book2.modify();
        assertEq(book2.stolen(), 100, "second modify adds nothing");
        book2.fill(address(t));
        assertEq(t.calls(), 3, "fill after modify works");
    }
}
