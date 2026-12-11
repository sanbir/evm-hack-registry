// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): IOfferValidator.validateOffer is
// declared `view`, the fix Gondi shipped for H-16 (florida-contracts PR #381, confirmed in the
// 2024-05 mitigation review). MultiSourceLoan therefore calls the offer validator with
// STATICCALL. Everything else is byte-for-byte the vulnerable file, including the Exploit,
// the attacker's OfferValidator and the attack they run.
import "../patch/src/test/35218-h-16-validateoffer-reentry-to-manipulate-exchangerate-code4r.sol";

// Patch verification for finding 35218 (Gondi H-16, validateOffer reentry).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35218-h-16-validateoffer-reentry-to-manipulate-exchangerate-code4r_exp.sol.
//
// Run: forge test --offline -vv

/// An honest offer validator: it only reads state, as the patched interface requires.
contract ViewValidator {
    Pool public pool;
    uint256 public maxPrincipal;

    constructor(Pool _pool, uint256 _maxPrincipal) {
        pool = _pool;
        maxPrincipal = _maxPrincipal;
    }

    function validateOffer(uint256 principalAmount) external view {
        require(principalAmount <= maxPrincipal, "principal too large");
        require(pool.isActive(), "pool inactive");
    }
}

contract ValidateOfferReentryPatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;
    // Same addresses as the PoC and the Playground (CREATE from 0x1111… at nonce 1).
    address constant EXPLOIT = 0x15452EC016c4dc8c549E7fe6Ff4b26324Ea8b7A4;
    address constant POOL = 0x671D353A77015fA0B747f24eb2a50b0E3340BD1d;
    address constant VALIDATOR = 0xbd4Fd5A3ceb32dA8dB79559A1C535578c0F8E57D;
    address constant LP = address(0xA11CE);

    function _deploy() internal returns (Exploit e) {
        vm.setNonce(ATTACKER, 1);
        vm.prank(ATTACKER);
        e = new Exploit();
    }

    /// Same attack, patched code: the validator callback is a STATICCALL, so its first state
    /// write fails, emitLoan reverts and run() reverts with empty data. No WETH moves.
    function test_patched_exploitBlocked() public {
        Exploit e = _deploy();
        assertEq(address(e), EXPLOIT, "exploit");
        assertEq(address(e.pool()), POOL, "pool");
        assertEq(address(e.validator()), VALIDATOR, "validator");
        Asset asset = e.asset();

        vm.expectRevert(bytes(""));
        e.run();

        // The whole run is rolled back: the validator got nothing, no loan was pulled.
        assertEq(asset.balanceOf(VALIDATOR), 0, "validator WETH");
        assertEq(e.validator().received(), 0, "validator payout");
        assertEq(e.receivedAssets(), 0, "exploit recorded payout");
        assertEq(e.loan().pulled(), 0, "no principal pulled");
        emit log_named_uint("validator WETH after patched run", asset.balanceOf(VALIDATOR));
    }

    /// The same steps run() performs, executed one by one so the seeded pool survives the
    /// reverting emitLoan: the redeem inside the callback is impossible, the attacker keeps
    /// only its 400 shares (worth 400 WETH) and the other LPs keep their 1,600 WETH claim.
    function test_patched_callbackRedeemBlocked_lpClaimsIntact() public {
        Exploit e = _deploy();
        Asset asset = e.asset();
        Pool pool = e.pool();
        MultiSourceLoan loan = e.loan();
        OfferValidator validator = e.validator();

        pool.acceptLoan(address(loan));
        pool.seed(address(validator), Terms.VICTIM, Terms.CASH, Terms.OUTSTANDING, Terms.ATTACKER_SHARES, Terms.VICTIM_SHARES);
        pool.approveSpender(address(loan));
        validator.arm(pool, Terms.ATTACKER_SHARES);
        assertEq(pool.previewRedeem(Terms.ATTACKER_SHARES), Terms.SPOT, "spot 400");

        vm.prank(address(e));
        vm.expectRevert(bytes(""));
        loan.emitLoan(Terms.PRINCIPAL, Terms.APR_BPS, Terms.PROTOCOL_FEE, address(validator));

        assertEq(asset.balanceOf(address(validator)), 0, "validator WETH");
        assertEq(pool.balanceOf(address(validator)), Terms.ATTACKER_SHARES, "attacker shares not redeemed");
        assertEq(asset.balanceOf(address(pool)), Terms.CASH, "pool cash");
        assertEq(pool.outstandingPrincipal(), Terms.OUTSTANDING, "no loan booked");
        assertEq(pool.exchangeRate(), Terms.RATE_SPOT, "rate 1.00");
        assertEq(pool.previewRedeem(Terms.VICTIM_SHARES), Terms.VICTIM_SHARES, "other LPs claim 1,600 WETH");
        emit log_named_uint("other LPs claim", pool.previewRedeem(Terms.VICTIM_SHARES));
    }

    /// Honest flow on the patched code: a read-only validator approves the offer, the loan
    /// settles, the rate is back to 1.00 and an LP redeems at the fair rate.
    function test_patched_loanWithViewValidatorStillWorks() public {
        Asset asset = new Asset();
        Pool pool = new Pool(asset);
        MultiSourceLoan loan = new MultiSourceLoan(asset, pool); // borrower = this test
        ViewValidator validator = new ViewValidator(pool, Terms.PRINCIPAL);

        pool.acceptLoan(address(loan));
        pool.seed(LP, Terms.VICTIM, Terms.CASH, Terms.OUTSTANDING, Terms.ATTACKER_SHARES, Terms.VICTIM_SHARES);
        pool.approveSpender(address(loan));

        // The validator's own (read-only) checks still apply: 600 WETH is over its limit.
        vm.expectRevert(bytes("principal too large"));
        loan.emitLoan(600 ether, Terms.APR_BPS, Terms.PROTOCOL_FEE, address(validator));

        loan.emitLoan(Terms.PRINCIPAL, Terms.APR_BPS, Terms.PROTOCOL_FEE, address(validator));

        assertEq(loan.pulled(), Terms.PRINCIPAL, "loan settled");
        assertEq(asset.balanceOf(address(this)), Terms.PRINCIPAL, "borrower got 500 WETH");
        assertEq(asset.balanceOf(address(pool)), Terms.CASH - Terms.PRINCIPAL, "pool cash 500");
        assertEq(pool.outstandingPrincipal(), Terms.OUTSTANDING + Terms.PRINCIPAL, "booked 1,500");
        assertEq(pool.exchangeRate(), Terms.RATE_SPOT, "rate back to 1.00");

        vm.prank(LP);
        uint256 out = pool.redeem(Terms.ATTACKER_SHARES, LP);
        assertEq(out, Terms.SPOT, "fair redeem 400");
        assertEq(asset.balanceOf(LP), Terms.SPOT, "LP received 400 WETH");

    }
}
