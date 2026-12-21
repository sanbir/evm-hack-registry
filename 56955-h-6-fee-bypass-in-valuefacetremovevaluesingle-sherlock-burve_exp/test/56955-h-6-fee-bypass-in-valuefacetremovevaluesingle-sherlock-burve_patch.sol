// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ValueFacet.removeValueSingle
// prorates realTax from realRemoved, the substitution Burve shipped in commit ca58c88.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// run it performs.
import "../patch/src/test/56955-h-6-fee-bypass-in-valuefacetremovevaluesingle-sherlock-burve.sol";

// Patch verification for finding 56955 (fee bypass in ValueFacet.removeValueSingle).
// The control (the fee is skipped on the original code) is the PoC's own test,
// test/56955-h-6-fee-bypass-in-valuefacetremovevaluesingle-sherlock-burve_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56955PatchTest is Test {
    /// Same run, patched facet: realTax is 100, so the exploit's check that the fee
    /// was skipped fails and the removal is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Closure closure = e.closure();
        ValueFacet facet = e.facet();

        vm.expectRevert(bytes("fee skipped"));
        e.run();

        // The run was rolled back: the facet still holds the 1000, the caller got nothing,
        // and earnings were not updated by a completed skip.
        assertEq(token.balanceOf(address(facet)), 1_000 ether, "facet still holds 1000");
        assertEq(token.balanceOf(address(e)), 0, "caller received nothing");
        assertEq(closure.earnings(), 0, "no completed removal");
        assertEq(facet.realTaxCharged(), 0, "no completed fee skip");
    }

    /// An honest single-token removal still pays the caller, now net of the 10% fee.
    function test_patched_singleRemovalKeepsFee() public {
        Token token = new Token();
        Closure closure = new Closure();
        ValueFacet facet = new ValueFacet(token, closure);
        token.mint(address(facet), 1_000 ether);

        uint256 got = facet.removeValueSingle(address(this), 1, 1, 0, address(token), 0);
        assertEq(got, 900 ether, "user net of fee");
        assertEq(facet.realTaxCharged(), 100 ether, "realTax is 100");
        assertEq(closure.earnings(), 100 ether, "protocol kept 100");
        assertEq(token.balanceOf(address(this)), 900 ether, "caller paid 900");
        assertEq(token.balanceOf(address(facet)), 100 ether, "fee stayed in the facet");

        // minReceive still binds: 900 is below a 901 floor, so the payout reverts.
        Token token2 = new Token();
        Closure closure2 = new Closure();
        ValueFacet facet2 = new ValueFacet(token2, closure2);
        token2.mint(address(facet2), 1_000 ether);
        vm.expectRevert(bytes("slip"));
        facet2.removeValueSingle(address(this), 1, 1, 0, address(token2), 901 ether);
        assertEq(token2.balanceOf(address(facet2)), 1_000 ether, "slippage revert keeps the tokens");
    }
}
