// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {
    DealToken,
    EntityType,
    EntityTypeCheckFailed,
    Exploit,
    QuadrataKYCVerifier,
    QuadrataReader
} from "../patch/src/test/37958-bypass-of-entitytype-check-when-null-attribute-is-returned-b.sol";

/// Patched-code tests for finding 37958 (Tradable / Spearbit).
/// The control (attack succeeds on the original code) is the PoC's own test:
/// test/37958-bypass-of-entitytype-check-when-null-attribute-is-returned-b_exp.sol
contract Finding37958PatchTest is Test {
    /// In this reduction only bytes32(1) means "is a business"; any other non-null
    /// value is an explicit "not a business" attribute (an attested individual).
    bytes32 constant BUSINESS = bytes32(uint256(1));
    bytes32 constant NOT_BUSINESS = keccak256("FALSE");

    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DealToken deal = e.dealToken();
        QuadrataKYCVerifier verifier = e.verifier();

        vm.expectRevert(bytes("null attribute"));
        e.run();

        assertEq(deal.balanceOf(address(e)), 0, "null attribute receives no allocation");
        assertEq(deal.totalSupply(), 0, "nothing was minted");
        assertFalse(verifier.eligible(address(e)), "null attribute is not marked eligible");
    }

    function _deploy(EntityType kind) internal returns (QuadrataReader reader, DealToken deal, QuadrataKYCVerifier verifier) {
        reader = new QuadrataReader();
        deal = new DealToken();
        verifier = new QuadrataKYCVerifier(reader, deal, kind);
        deal.setMinter(address(verifier));
    }

    function test_patched_attestedIndividualStillReceivesAllocation() public {
        (QuadrataReader reader, DealToken deal, QuadrataKYCVerifier verifier) = _deploy(EntityType.Individual);
        address alice = makeAddr("alice");
        reader.setDID(alice, bytes32("did"));
        reader.setBusiness(alice, NOT_BUSINESS);

        assertTrue(verifier.verifyEligibility(alice), "eligibility returned");
        assertEq(deal.balanceOf(alice), 1000 ether, "individual receives the allocation");
        assertTrue(verifier.eligible(alice), "individual is marked eligible");
    }

    function test_patched_entityTypeChecksStillWork() public {
        // A business is still kept out of an Individual-only deal.
        (QuadrataReader reader, DealToken deal, QuadrataKYCVerifier verifier) = _deploy(EntityType.Individual);
        address corp = makeAddr("corp");
        reader.setDID(corp, bytes32("did"));
        reader.setBusiness(corp, BUSINESS);
        vm.expectRevert(abi.encodeWithSelector(EntityTypeCheckFailed.selector, corp));
        verifier.verifyEligibility(corp);
        assertEq(deal.balanceOf(corp), 0, "business gets nothing from an Individual deal");

        // ...and a business still enters a Business-only deal.
        (QuadrataReader reader2, DealToken deal2, QuadrataKYCVerifier verifier2) = _deploy(EntityType.Business);
        reader2.setDID(corp, bytes32("did"));
        reader2.setBusiness(corp, BUSINESS);
        assertTrue(verifier2.verifyEligibility(corp), "business deal accepts a business");
        assertEq(deal2.balanceOf(corp), 1000 ether, "business receives the Business allocation");
    }
}
