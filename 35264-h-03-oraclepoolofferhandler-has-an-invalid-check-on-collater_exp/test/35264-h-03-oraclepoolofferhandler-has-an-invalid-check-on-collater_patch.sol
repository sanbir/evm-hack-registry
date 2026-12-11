// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OraclePoolOfferHandler.validateOffer
// reverts when `_collateralTokenId < min || _collateralTokenId > max`, as the Code4rena finding
// recommends. Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the run it performs.
import "../patch/src/test/35264-h-03-oraclepoolofferhandler-has-an-invalid-check-on-collater.sol";

// Patch verification for finding 35264 (Gondi H-03, range check written with &&).
// The control (token 999 pulls 1,000 WETH on the original code) is the PoC's own test,
// test/35264-h-03-oraclepoolofferhandler-has-an-invalid-check-on-collater_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35264PatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;
    // Same addresses as the PoC and the Playground (attacker nonce 1).
    address constant EXPLOIT = 0x15452EC016c4dc8c549E7fe6Ff4b26324Ea8b7A4;
    address constant HANDLER = 0x671D353A77015fA0B747f24eb2a50b0E3340BD1d;
    address constant LOAN = 0xce01759B82FD6cbf9DA468ae79fdcACc4605a5c5;

    function _deploy() internal returns (Exploit e) {
        vm.setNonce(ATTACKER, 1);
        vm.prank(ATTACKER);
        e = new Exploit();
        assertEq(address(e), EXPLOIT, "exploit");
        assertEq(address(e.handler()), HANDLER, "handler");
        assertEq(address(e.loan()), LOAN, "loan");
    }

    /// Same attack, patched handler: token 999 is outside 1-10, so validateOffer reverts with
    /// InvalidInputError before any principal is pulled.
    function test_patched_exploitBlocked() public {
        Exploit e = _deploy();

        vm.expectRevert(OraclePoolOfferHandler.InvalidInputError.selector);
        e.run();

        // The run was rolled back: no loan opened, nothing moved.
        assertEq(e.openedId(), 0, "no loan opened");
        assertEq(e.pulled(), 0, "nothing pulled");
        assertEq(e.loan().collateralTokenId(), 0, "no collateral recorded");
        assertEq(e.asset().balanceOf(address(e)), 0, "borrower got nothing");

        // The same loan request with the lender funded outside the reverted run:
        // the lender keeps its 1,000 WETH.
        Asset asset = e.asset();
        MultiSourceLoan loan = e.loan();
        e.handler().configure(Terms.MIN_ID, Terms.MAX_ID, Terms.FLOOR, Terms.FACTOR_BPS);
        asset.mintAndApprove(Terms.LENDER, address(loan), Terms.PRINCIPAL);

        vm.expectRevert(OraclePoolOfferHandler.InvalidInputError.selector);
        loan.emitLoan(Terms.BAD_ID, Terms.PRINCIPAL);

        assertEq(asset.balanceOf(Terms.LENDER), Terms.PRINCIPAL, "lender keeps 1,000 WETH");
        assertEq(asset.balanceOf(address(e)), 0, "borrower");
        assertEq(loan.pulled(), 0, "pulled");
        emit log_named_uint("lender WETH after blocked loan", asset.balanceOf(Terms.LENDER));
    }

    /// Honest loans still open: ids inside [1, 10], both bounds included, draw the range's
    /// 1,000 WETH cap; ids just outside (0 and 11) revert; the principal cap still applies.
    function test_patched_inRangeLoansStillOpen() public {
        Exploit e = _deploy();
        Asset asset = e.asset();
        OraclePoolOfferHandler handler = e.handler();
        MultiSourceLoan loan = e.loan();
        handler.configure(Terms.MIN_ID, Terms.MAX_ID, Terms.FLOOR, Terms.FACTOR_BPS);

        // Bounds: 1 and 10 are inside the range.
        (uint256 p1, uint256 cap1) = handler.validateOffer(Terms.MIN_ID, Terms.PRINCIPAL);
        assertEq(p1, Terms.PRINCIPAL, "min id accepted");
        assertEq(cap1, Terms.PRINCIPAL, "cap 1,000 WETH");
        (uint256 p10,) = handler.validateOffer(Terms.MAX_ID, Terms.PRINCIPAL);
        assertEq(p10, Terms.PRINCIPAL, "max id accepted");

        // Just outside the range on either side.
        vm.expectRevert(OraclePoolOfferHandler.InvalidInputError.selector);
        handler.validateOffer(Terms.MIN_ID - 1, Terms.PRINCIPAL);
        vm.expectRevert(OraclePoolOfferHandler.InvalidInputError.selector);
        handler.validateOffer(Terms.MAX_ID + 1, Terms.PRINCIPAL);

        // The principal cap is unchanged for in-range ids.
        vm.expectRevert(OraclePoolOfferHandler.InvalidPrincipalAmountError.selector);
        handler.validateOffer(5, Terms.PRINCIPAL + 1);

        // A full loan on an in-range NFT: 1,000 WETH moves from the lender to the borrower.
        asset.mintAndApprove(Terms.LENDER, address(loan), Terms.PRINCIPAL);
        uint256 id = loan.emitLoan(Terms.MAX_ID, Terms.PRINCIPAL);
        assertEq(id, Terms.MAX_ID, "opened on id 10");
        assertEq(loan.collateralTokenId(), Terms.MAX_ID, "collateral id");
        assertEq(loan.pulled(), Terms.PRINCIPAL, "pulled");
        assertEq(asset.balanceOf(address(e)), Terms.PRINCIPAL, "borrower received principal");
        assertEq(asset.balanceOf(Terms.LENDER), 0, "lender lent");
    }
}
