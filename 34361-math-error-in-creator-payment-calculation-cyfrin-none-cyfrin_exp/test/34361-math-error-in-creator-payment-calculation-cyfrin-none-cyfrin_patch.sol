// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): sendFunctionsRequest divides
// by 10000 + the offer's advertiserFeePercentageBP, the fee maxValueUsdc was grossed up
// with, as Cyfrin recommended. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/34361-math-error-in-creator-payment-calculation-cyfrin-none-cyfrin.sol";

// Patch verification for finding 34361 (creator payment divides by the creator fee).
// The control (the creator is underpaid on the original code) is the PoC's own test,
// test/34361-math-error-in-creator-payment-calculation-cyfrin-none-cyfrin_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding34361PatchTest is Test {
    /// Same run, patched offers contract: the relayed maximum is the fair 100000000, so the
    /// run's check that the creator got the short 91666666 fails and the run is rolled back.
    /// The same offer, settled again, pays the creator the full offer.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        USDC usdc = e.usdc();
        TunnlTwitterOffers offers = e.offers();

        vm.expectRevert(bytes("relayed maximum"));
        e.run();

        // Rolled back: no short payout happened.
        assertEq(usdc.balanceOf(address(e)), 0, "creator was not paid the short amount");
        assertEq(offers.relayedPayment(), 0, "no short maximum relayed");

        // The exploit's exact setup, settled on the patched code: the creator gets the offer.
        offers.setConfig(2000, 1000);
        offers.openOffer(1, 110_000_000, 0, 1000, address(e));
        usdc.mint(address(offers), 110_000_000);
        uint256 quoted = offers.sendFunctionsRequest(1);

        assertEq(quoted, 100_000_000, "relayed maximum is the fair offer");
        assertEq(offers.relayedPayment(), 100_000_000, "relayed 100000000");
        assertEq(usdc.balanceOf(address(e)), 100_000_000, "creator paid the full offer");
        assertEq(usdc.balanceOf(address(offers)), 10_000_000, "only the 1000 bp advertiser fee stays");
        emit log_named_uint("patched paid", usdc.balanceOf(address(e)));
    }

    /// The patched payout is the offer for any fee mix: with a flat fee, with a creator fee
    /// below the advertiser fee (the original formula over-quoted and hit "Exceeds max"),
    /// and when the config's advertiser fee has changed since the offer was created.
    function test_patched_creatorPaidOfferForAnyFees() public {
        USDC usdc = new USDC();
        TunnlTwitterOffers offers = new TunnlTwitterOffers(address(usdc));
        address creatorA = address(0xA11CE);
        address creatorB = address(0xB0B);

        // Creator fee 500 bp < advertiser fee 1000 bp, flat fee 5 USDC:
        // maxValueUsdc = 100000000 * 1.1 + 5000000 = 115000000.
        offers.setConfig(500, 1000);
        offers.openOffer(1, 115_000_000, 5_000_000, 1000, creatorA);
        usdc.mint(address(offers), 115_000_000);
        assertEq(offers.sendFunctionsRequest(1), 100_000_000, "flat fee and lower creator fee: offer");
        assertEq(usdc.balanceOf(creatorA), 100_000_000, "creator A paid the offer");
        assertEq(usdc.balanceOf(address(offers)), 15_000_000, "flat fee + advertiser fee stay");

        // The config's advertiser fee is now 2500 bp, but offer 2 was grossed up at 1000 bp:
        // the payout follows the fee stored on the offer.
        offers.setConfig(2000, 2500);
        offers.openOffer(2, 55_000_000, 0, 1000, creatorB);
        usdc.mint(address(offers), 55_000_000);
        assertEq(offers.sendFunctionsRequest(2), 50_000_000, "stored offer fee wins over config");
        assertEq(usdc.balanceOf(creatorB), 50_000_000, "creator B paid the offer");
        assertEq(usdc.balanceOf(address(offers)), 20_000_000, "fees of both offers stay");
    }
}
