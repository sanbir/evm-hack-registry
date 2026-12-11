// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OracleBook.oracleHeartbeat
// calls OracleLib.setNumRows(gcOracleId, 0) on the expired oracle it removes instead of
// setNumRows(oracleId, 0) on the live caller, as the OtterSec remediation asks.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/47982-incorrect-oracle-garbage-collection-ottersec-none-switchboar.sol";

// Patch verification for finding 47982 (Switchboard oracleHeartbeat garbage-collects the
// wrong oracle). The control (the live oracle is dropped and the trader is paid 0 on the
// original code) is the PoC's own test,
// test/47982-incorrect-oracle-garbage-collection-ottersec-none-switchboar_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding47982PatchTest is Test {
    address internal constant DEAD = address(0xDEAD);
    address internal constant LIVE = address(0xBEEF);
    uint256 internal constant FAIR = 2000 ether;

    /// Same run, patched heartbeat: garbage collection clears the expired oracle, so the
    /// live oracle keeps numRows == 1 and the exploit's check that it was dropped fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OracleBook book = e.book();
        SettleToken token = e.token();
        address trader = address(e.trader());

        vm.expectRevert(bytes("live dropped"));
        e.run();

        // The run was rolled back: nothing was settled short.
        assertEq(book.paid(), 0, "no settlement recorded");
        assertEq(book.queueLength(), 0, "enrolments rolled back");
        assertEq(token.balanceOf(address(book)), 0, "mint rolled back");

        // The same sequence the exploit performs, step by step, against the patched book.
        book.enroll(DEAD, int256(500 ether), 0);
        book.enroll(LIVE, int256(FAIR), block.timestamp);
        token.mint(address(book), FAIR);
        book.oracleHeartbeat(LIVE);

        assertEq(book.numRows(LIVE), 1, "live oracle kept");
        assertEq(book.numRows(DEAD), 0, "expired oracle cleared");
        assertEq(book.queueLength(), 1, "expired oracle removed");
        assertEq(book.oracleAt(0), LIVE, "live oracle is the remaining member");
        assertEq(book.latestPrice(), int256(FAIR), "read is the live price");

        book.settle();
        assertEq(book.paid(), FAIR, "trader paid the fair 2000e18");
        assertEq(token.balanceOf(trader), FAIR, "trader balance");
        assertEq(token.balanceOf(address(book)), 0, "book keeps nothing");
        console2.log("patched payout to trader");
        console2.log(token.balanceOf(trader));
    }

    /// The patched heartbeat still refreshes the caller and leaves a queue of fresh oracles
    /// alone: when the garbage-collection target is not expired, nothing is removed and no
    /// numRows changes.
    function test_patched_heartbeatKeepsFreshOracles() public {
        SettleToken token = new SettleToken();
        Trader trader = new Trader();
        OracleBook book = new OracleBook(token, address(trader));
        address a = address(0xA11CE);
        address b = address(0xB0B);

        book.enroll(a, int256(1500 ether), block.timestamp);
        book.enroll(b, int256(FAIR), block.timestamp);
        book.oracleHeartbeat(b);

        assertEq(book.queueLength(), 2, "no oracle collected");
        assertEq(book.oracleAt(0), a, "slot 0 unchanged");
        assertEq(book.oracleAt(1), b, "slot 1 unchanged");
        assertEq(book.numRows(a), 1, "a still one queue");
        assertEq(book.numRows(b), 1, "b still one queue");
        assertEq(book.latestPrice(), int256(1500 ether), "first fresh oracle is read");

        token.mint(address(book), 1500 ether);
        book.settle();
        assertEq(token.balanceOf(address(trader)), 1500 ether, "settled at the read price");
    }
}
