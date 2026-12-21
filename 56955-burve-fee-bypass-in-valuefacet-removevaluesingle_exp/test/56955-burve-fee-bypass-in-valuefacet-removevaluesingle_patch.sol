// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import {Test} from "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ValueSingleFacet
// computes realTax from realRemoved instead of the still-zero return variable
// removedBalance, the substitution Burve shipped in commit ca58c88. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run
// it performs.
import {
    Exploit,
    ValueSingleFacet,
    Closure,
    Vertex,
    MiniToken
} from "../patch/src/test/56955-burve-fee-bypass-in-valuefacet-removevaluesingle.sol";

// Patch verification for finding 56955 (fee bypass in ValueFacet.removeValueSingle).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56955-burve-fee-bypass-in-valuefacet-removevaluesingle_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56955PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint16 internal constant CID = 1;
    uint128 internal constant VALUE = 1000e18;
    uint256 internal constant RESERVE = 5000e18;
    uint256 internal constant FEE = 10e18;
    uint256 internal constant PAYOUT = 990e18;

    /// Same run, patched removeValueSingle: the 1% fee is collected, so the
    /// exploit's check that collectedFee == 0 fails and nothing is marked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        Vertex vertex = e.vertex();
        Closure closure = e.closure();

        vm.expectRevert(bytes("fee was collected"));
        e.run();

        // The run was rolled back: no fee-bypass harm marked, reserve intact.
        assertEq(token.balanceOf(SINK), 0, "nothing marked at sink");
        assertEq(token.balanceOf(address(e)), 0, "user received nothing after revert");
        assertEq(token.balanceOf(address(vertex)), RESERVE, "reserve unchanged after revert");
        assertEq(closure.earnings(0), 0, "earnings unchanged after revert");
        assertEq(e.collectedFee(), 0, "collected fee not recorded");
        assertEq(e.received(), 0, "payout not recorded");
        assertEq(e.profit(), 0, "harm not recorded");
    }

    /// Honest single-token removal through the patched facet: the 1% fee is
    /// collected, the user is paid the remainder, and the slippage bound still
    /// applies.
    function test_patched_removeValueSingleCollectsFee() public {
        MiniToken token = new MiniToken();
        Vertex vertex = new Vertex(token);
        Closure closure = new Closure();
        ValueSingleFacet facet = new ValueSingleFacet(token, vertex, closure);
        token.mint(address(vertex), RESERVE);

        uint256 out = facet.removeValueSingle(
            address(this),
            CID,
            VALUE,
            0,
            address(token),
            uint128(PAYOUT)
        );

        assertEq(out, PAYOUT, "user paid realRemoved minus the 1% fee");
        assertEq(token.balanceOf(address(this)), PAYOUT, "recipient holds the net payout");
        assertEq(closure.earnings(0), FEE, "closure collected the 10e18 fee");
        // Facet withdrew 1000e18 from the vertex and forwarded 990e18; the 10e18
        // fee stays on the facet (addEarnings records it, it is not transferred).
        assertEq(token.balanceOf(address(vertex)), RESERVE - VALUE, "vertex paid the full realRemoved");
        assertEq(token.balanceOf(address(facet)), FEE, "fee remains on the facet");

        // minReceive above the net payout still reverts.
        vm.expectRevert();
        facet.removeValueSingle(
            address(this),
            CID,
            VALUE,
            0,
            address(token),
            uint128(PAYOUT + 1)
        );
        assertEq(token.balanceOf(address(this)), PAYOUT, "failed removal paid nothing extra");
        assertEq(closure.earnings(0), FEE, "failed removal collected no extra fee");
    }
}
