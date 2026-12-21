// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Closure.removeValueSingle
// returns the full remove, and ValueFacet pays the caller net of tax, matching the
// accounting Burve shipped in commit ca58c88. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/56957-h-8-valuefacetremovevaluesingle-will-withdraw-less-than-requ.sol";

// Patch verification for finding 56957 (removeValueSingle withdraws less than required).
// The control (the vault releases only the taxed amount on the original code) is the
// PoC's own test, test/56957-h-8-valuefacetremovevaluesingle-will-withdraw-less-than-requ_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56957PatchTest is Test {
    /// Same run, patched contracts: the vault releases 1000e18, so the exploit's
    /// check that it released only 990e18 reverts and the shortfall is never minted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        Vertex vertex = e.vertex();
        ValueFacet facet = e.vuln();

        vm.expectRevert(bytes("vault released != removedBalance"));
        e.run();

        // The run was rolled back, including the mint at the start of run():
        // the vault is empty, the caller got nothing, and the harm probe is empty.
        assertEq(token.balanceOf(address(vertex)), 0, "mint rolled back");
        assertEq(vertex.totalReleased(), 0, "nothing released");
        assertEq(token.balanceOf(address(e)), 0, "caller received nothing");
        assertEq(token.balanceOf(address(facet)), 0, "facet holds nothing");
        assertEq(facet.earningsBooked(), 0, "no completed booking");
        assertEq(token.balanceOf(address(0xD00d)), 0, "harm probe empty");
    }

    /// An honest single-token removal still pays the caller net of the 1% tax,
    /// and the vault releases enough to back both the payout and the booked tax.
    function test_patched_removeStillPaysNetOfTax() public {
        MiniToken token = new MiniToken();
        Vertex vertex = new Vertex(IERC20(address(token)));
        Closure closure = new Closure();
        ValueFacet facet = new ValueFacet(vertex, closure, IERC20(address(token)));
        token.mint(address(vertex), 1000 ether);

        facet.removeValueSingle(1000 ether, address(this));

        assertEq(vertex.totalReleased(), 1000 ether, "vault released gross");
        assertEq(token.balanceOf(address(this)), 990 ether, "caller paid net of tax");
        assertEq(token.balanceOf(address(facet)), 10 ether, "tax stayed in the facet");
        assertEq(token.balanceOf(address(vertex)), 0, "vault emptied");
        assertEq(facet.userReceived(), 990 ether, "userReceived is net of tax");
        assertEq(facet.earningsBooked(), 10 ether, "tax booked");
        assertEq(token.balanceOf(address(facet)), facet.earningsBooked(), "booked tax is backed");
    }
}
