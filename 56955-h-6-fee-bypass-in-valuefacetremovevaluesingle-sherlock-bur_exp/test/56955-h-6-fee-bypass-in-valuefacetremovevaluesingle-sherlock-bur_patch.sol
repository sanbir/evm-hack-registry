// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ValueFacet.removeValueSingle
// prorates realTax from realRemoved, the one-line change Burve shipped in commit ca58c88.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// removal it runs. ValueFacetFixed is left unchanged.
import "../patch/src/test/56955-h-6-fee-bypass-in-valuefacetremovevaluesingle-sherlock-bur.sol";

// Patch verification for finding 56955 (fee bypass in ValueFacet.removeValueSingle).
// The control (the protocol books 0 fee on the original code) is the PoC's own test,
// test/56955-h-6-fee-bypass-in-valuefacetremovevaluesingle-sherlock-bur_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56955PatchTest is Test {
    uint256 internal constant REMOVED_NOMINAL = 100e18;
    uint256 internal constant NOMINAL_TAX = 5e18;
    uint256 internal constant FUNDED = 1_000e18;

    /// Same Exploit.run(), patched ValueFacet: the fee is charged, so the run's
    /// post-fee skim arithmetic underflows and the whole call reverts. The
    /// Exploit's Token/Closure/Vertex/ValueFacet deploys roll back with it.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();

        vm.expectRevert(stdError.arithmeticError);
        exp.run();

        // run() deploys the victim contracts inside the same call, so a revert
        // rolls those deploys back. The Exploit holds no facet and captured no fee.
        assertEq(address(exp.token()), address(0), "token deploy rolled back");
        assertEq(address(exp.closure()), address(0), "closure deploy rolled back");
        assertEq(address(exp.facet()), address(0), "facet deploy rolled back");

        // Same removal the Exploit makes, without the post-run skim: the protocol
        // books the 5e18 fee and the remover keeps 95e18, so the 5e18 bypass is gone.
        Token t = new Token();
        Closure c = new Closure();
        Vertex v = new Vertex();
        ValueFacet facet = new ValueFacet(t, c, v);
        t.mint(address(facet), FUNDED);
        v.fund(FUNDED);
        c.set(REMOVED_NOMINAL, NOMINAL_TAX);
        uint256 got = facet.removeValueSingle(address(exp), 1, uint128(REMOVED_NOMINAL), 0, address(t), 0);
        assertEq(c.earnings(), NOMINAL_TAX, "protocol booked the fee");
        assertEq(got, REMOVED_NOMINAL - NOMINAL_TAX, "remover did not keep the full amount");
        assertEq(t.balanceOf(address(exp)), REMOVED_NOMINAL - NOMINAL_TAX, "remover payout");
        console2.log("patched fee booked after same removal");
        console2.log(c.earnings());
        console2.log("patched remover received");
        console2.log(got);
    }

    /// Honest single-token removal through the patched facet still works: the
    /// protocol books the priced fee and the remover keeps only the post-fee amount.
    function test_patched_removeValueSingleChargesFee() public {
        Token t = new Token();
        Closure c = new Closure();
        Vertex v = new Vertex();
        ValueFacet facet = new ValueFacet(t, c, v);

        t.mint(address(facet), FUNDED);
        v.fund(FUNDED);
        c.set(REMOVED_NOMINAL, NOMINAL_TAX);

        address remover = address(0xBEEF);
        uint256 got = facet.removeValueSingle(remover, 1, uint128(REMOVED_NOMINAL), 0, address(t), 0);

        assertEq(c.earnings(), NOMINAL_TAX, "patched path books the fee");
        assertEq(got, REMOVED_NOMINAL - NOMINAL_TAX, "remover keeps only post-fee amount");
        assertEq(t.balanceOf(remover), REMOVED_NOMINAL - NOMINAL_TAX, "payout mismatch");
        assertEq(t.balanceOf(address(facet)), FUNDED - (REMOVED_NOMINAL - NOMINAL_TAX), "facet keeps the fee");
        assertEq(v.reserve(), FUNDED - REMOVED_NOMINAL, "vertex reserve tracks realRemoved");
        console2.log("patched fee booked");
        console2.log(c.earnings());
        console2.log("patched remover received");
        console2.log(got);
    }
}
