// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Edge.calcLowerImplied
// computes ((x << 128) / y) << 64, the assignment Burve shipped in f383c7f.
// Everything else is byte-for-byte the vulnerable file, including the fixedMath
// branch, the Exploit, and the run it performs.
import "../patch/src/test/55208-c-01-incorrect-parenthesis-usage-results-in-a-completely-wro.sol";

// Patch verification for finding 55208 (Edge.calcLowerImplied parentheses).
// The control (the quote pays 0 on the original code) is the PoC's own test,
// test/55208-c-01-incorrect-parenthesis-usage-results-in-a-completely-wro_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55208PatchTest is Test {
    /// Same run, patched edge: the quote pays 5 ether, so the exploit's check that
    /// it paid 0 reverts and the escrow never leaves the reserve.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        Edge edge = e.edge();
        Reserve reserve = e.reserve();

        assertEq(token.balanceOf(address(reserve)), 10 ether, "seed");
        assertEq(token.balanceOf(address(edge)), 0, "edge starts empty");
        assertEq(token.balanceOf(address(e)), 0, "lp starts empty");

        vm.expectRevert(bytes("buggy payout"));
        e.run();

        assertEq(token.balanceOf(address(edge)), 0, "nothing stuck on the edge");
        assertEq(token.balanceOf(address(e)), 0, "lp received nothing");
        assertEq(token.balanceOf(address(e.fixedEdge())), 0, "fixed edge untouched");
        assertEq(token.balanceOf(address(reserve)), 10 ether, "both budgets still in the reserve");
        assertEq(e.buggyPaid(), 0, "payout not stored");
        assertEq(e.stuck(), 0, "stuck not stored");
        assertEq(edge.lastPaid(), 0, "quote not committed");

        console2.log("patched run reverted; reserve still holds");
        console2.log(token.balanceOf(address(reserve)));
    }

    /// An honest quote through the patched formula pays the escrowed amount and
    /// leaves the edge empty. The pre-existing fixedMath branch returns the same ratio.
    function test_patched_quotePaysEscrow() public {
        Asset token = new Asset();
        Edge edge = new Edge(token, false);
        Edge fixedEdge = new Edge(token, true);

        uint256 ratio = edge.calcLowerImplied(1000, 200);
        assertEq(ratio, uint256(5) << 192, "1000/200 is 5 in Q192");
        assertEq(fixedEdge.calcLowerImplied(1000, 200), ratio, "fixedMath branch agrees");
        assertEq(edge.calcLowerImplied(200, 100), uint256(2) << 192, "200/100 is 2 in Q192");
        assertEq(fixedEdge.calcLowerImplied(200, 100), edge.calcLowerImplied(200, 100), "200/100 agrees");

        token.mint(address(this), 7 ether);
        token.transfer(address(edge), 5 ether);
        uint256 paid = edge.payQuote(1000, 200);
        assertEq(paid, 5 ether, "pays 5");
        assertEq(edge.lastPaid(), 5 ether, "stored");
        assertEq(token.balanceOf(address(edge)), 0, "edge empty");
        assertEq(token.balanceOf(address(this)), 7 ether, "caller holds the 5 plus the unused 2");

        token.transfer(address(fixedEdge), 2 ether);
        uint256 paidFixed = fixedEdge.payQuote(200, 100);
        assertEq(paidFixed, 2 ether, "fixedMath pays 2");
        assertEq(token.balanceOf(address(fixedEdge)), 0, "fixed edge empty");
        assertEq(fixedEdge.lastPaid(), 2 ether, "fixed stored");

        console2.log("patched payQuote 1000/200");
        console2.log(paid);
        console2.log("patched payQuote 200/100");
        console2.log(paidFixed);
    }
}
