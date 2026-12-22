// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Marketplace.acceptOffer() and
// Marketplace.buy() revert with MismatchedCurrency() when the request's currency is not the
// contract's acceptedCurrency, as the Pashov finding recommends. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    Marketplace,
    MiniToken,
    ListingParams,
    ListingRequest,
    OfferParams,
    OfferRequest,
    MismatchedCurrency
} from "../patch/src/test/62542-h-05-currency-validation-missing-in-listing-and-offer-reques.sol";

// Patch verification for finding 62542 (RipIt [H-05], currency validation missing).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62542-h-05-currency-validation-missing-in-listing-and-offer-reques_exp.sol.
//
// Run offline: forge test --offline -vv
contract CurrencyValidationPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant FEE_RECEIVER = 0x0000000000000000000000000000000000000055;
    address internal constant SELLER = 0x0000000000000000000000000000000000000077;
    address internal constant BUYER = 0x0000000000000000000000000000000000000099;

    uint256 internal constant PRICE = 40_000_000_000; // 40,000 USDC @ 6 decimals
    uint256 internal constant FEE = 1_000_000_000; //  1,000 USDC fee (2.5%)

    function _offer(address currency, address requester) internal view returns (OfferParams memory p) {
        p.request = OfferRequest({
            tokenContractAddress: address(0),
            tokenId: 0,
            price: PRICE,
            offerCurrency: currency,
            deadline: type(uint256).max,
            requester: requester,
            chainId: block.chainid
        });
        p.receiver = SELLER;
    }

    function _listing(address currency) internal view returns (ListingParams memory p) {
        p.request = ListingRequest({
            tokenContractAddress: address(0),
            tokenId: 0,
            price: PRICE,
            acceptedCurrency: currency,
            deadline: type(uint256).max,
            owner: SELLER,
            chainId: block.chainid
        });
        p.receiver = BUYER;
    }

    /// Same Exploit, same run(), patched Marketplace: the worthless-token offer reverts with
    /// MismatchedCurrency(), so run() unwinds before any phantom fee is booked or locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        address predictedMarketplace = vm.computeCreateAddress(address(e), 3);
        address predictedMarker = vm.computeCreateAddress(address(e), 4);

        vm.expectRevert(MismatchedCurrency.selector);
        e.run();

        // Nothing was booked, bricked or locked: every effect of run() was rolled back.
        assertEq(e.buggyTotalPendingFees(), 0, "no phantom fee booked");
        assertFalse(e.shutdownReverted(), "fee withdrawal not bricked");
        assertEq(e.lockedRealUsdc(), 0, "no USDC locked");
        assertEq(e.marketplaceAddr(), address(0), "run() rolled back");
        assertEq(predictedMarketplace.code.length, 0, "marketplace creation rolled back");
        assertEq(predictedMarker.code.length, 0, "no LOCKED-USDC marker minted to the SINK");
    }

    /// The attack's steps one by one against a patched Marketplace: the legit USDC offer books a
    /// fully backed fee, the worthless-token offer is rejected, and emergencyShutdown pays the
    /// fee receiver the real 1,000 USDC.
    function test_patched_feesStayWithdrawableAfterAttackOffer() public {
        MiniToken usdc = new MiniToken("USD Coin", "USDC", 6);
        MiniToken worthless = new MiniToken("Worthless", "WORTH", 18);
        Marketplace mkt = new Marketplace(address(usdc), address(this), FEE_RECEIVER, 250);
        usdc.mint(address(this), PRICE);
        worthless.mint(address(this), PRICE);
        usdc.approve(address(mkt), type(uint256).max);
        worthless.approve(address(mkt), type(uint256).max);

        OfferParams[] memory legit = new OfferParams[](1);
        legit[0] = _offer(address(usdc), address(this));
        mkt.acceptOffer(legit);
        assertEq(mkt.totalPendingFees(), FEE, "backed fee booked");
        assertEq(usdc.balanceOf(SELLER), PRICE - FEE, "seller paid in USDC");
        assertEq(usdc.balanceOf(address(mkt)), FEE, "real USDC held");

        OfferParams[] memory atk = new OfferParams[](1);
        atk[0] = _offer(address(worthless), address(this));
        vm.expectRevert(MismatchedCurrency.selector);
        mkt.acceptOffer(atk);

        assertEq(mkt.totalPendingFees(), FEE, "no phantom fee");
        assertEq(worthless.balanceOf(address(mkt)), 0, "no worthless fee pulled");

        mkt.emergencyShutdown();
        assertEq(usdc.balanceOf(FEE_RECEIVER), FEE, "fee receiver paid the real 1,000 USDC");
        assertEq(mkt.totalPendingFees(), 0, "fees settled");
        assertEq(mkt.acceptedCurrency(), address(0), "shutdown completed");

        // After shutdown no offer can trade any more, which the finding also asked for.
        usdc.mint(address(this), PRICE);
        vm.expectRevert(MismatchedCurrency.selector);
        mkt.acceptOffer(legit);
    }

    /// Honest buy() still works when the listing is priced in acceptedCurrency, and a listing
    /// signed for another currency is rejected instead of charging the payee in a different token.
    function test_patched_buyWithAcceptedCurrencyStillWorks() public {
        MiniToken usdc = new MiniToken("USD Coin", "USDC", 6);
        MiniToken other = new MiniToken("Other", "OTHER", 6);
        Marketplace mkt = new Marketplace(address(usdc), address(this), FEE_RECEIVER, 250);
        usdc.mint(BUYER, PRICE);
        vm.prank(BUYER);
        usdc.approve(address(mkt), type(uint256).max);

        ListingParams[] memory wrong = new ListingParams[](1);
        wrong[0] = _listing(address(other));
        vm.expectRevert(MismatchedCurrency.selector);
        mkt.buy(wrong, BUYER);

        ListingParams[] memory ok = new ListingParams[](1);
        ok[0] = _listing(address(usdc));
        mkt.buy(ok, BUYER);
        assertEq(usdc.balanceOf(SELLER), PRICE - FEE, "seller paid");
        assertEq(usdc.balanceOf(address(mkt)), FEE, "fee held");
        assertEq(mkt.totalPendingFees(), FEE, "fee booked and backed");

        mkt.emergencyShutdown();
        assertEq(usdc.balanceOf(FEE_RECEIVER), FEE, "fee withdrawable");
    }
}
