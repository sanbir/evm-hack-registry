// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _isInInitialCollateralShortFall
// prices the repurchase as bidAmount * bidPrice / 1e18 before the oracle call, the
// repurchase check Sigma Prime retested on commit e883f0e. Everything else is the
// vulnerable file, including Exploit and TermAuctionBidLockerFixed.
import "../patch/src/test/26301-bid-price-not-accounted-for-in-isininitialcollateralshortfa.sol";

// Patch verification for finding 26301 (bid price ignored in the initial collateral check).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/26301-bid-price-not-accounted-for-in-isininitialcollateralshortfa_exp.sol.
//
// Run offline: forge test --offline -vv
contract BidPriceCollateralPatchTest is Test {
    uint256 internal constant BID = 1000 ether;
    uint256 internal constant PRICE = 2 ether;
    uint256 internal constant COLLATERAL = 1000 ether;

    /// Same attack, patched locker: the 1000 bid at price 2 is a 2000 repurchase,
    /// 1000 collateral is short, and run() reverts before any principal is released.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        assertEq(exp.purchase().balanceOf(address(exp.locker())), BID, "setup: principal seeded");
        assertEq(exp.collateral().balanceOf(address(exp)), COLLATERAL, "setup: collateral seeded");

        vm.expectRevert(bytes("accepted"));
        exp.run();

        assertEq(exp.purchase().balanceOf(address(exp)), 0, "no principal");
        assertEq(exp.purchase().balanceOf(address(exp.locker())), BID, "principal stays");
        assertEq(exp.collateral().balanceOf(address(exp)), COLLATERAL, "collateral stays");
        assertEq(exp.collateral().balanceOf(address(exp.locker())), 0, "locker holds no collateral");
        assertEq(exp.locker().released(), 0, "nothing released");
        assertFalse(exp.locker().acceptedBid(), "not accepted");
        emit log_named_uint("principal stays", exp.purchase().balanceOf(address(exp.locker())));
        emit log_named_uint("attacker purchase", exp.purchase().balanceOf(address(exp)));
        emit log_named_uint("collateral stays", exp.collateral().balanceOf(address(exp)));
    }

    /// A bid whose collateral covers the priced repurchase (2000 for a 1000 bid at
    /// price 2) is still accepted and the principal is released.
    function test_patched_coveredRepurchaseReleasesPrincipal() public {
        Erc20 collateral = new Erc20("COLL");
        Erc20 purchase = new Erc20("PURCHASE");
        TermPriceOracle oracle = new TermPriceOracle();
        TermAuctionBidLocker locker = new TermAuctionBidLocker(oracle, address(purchase), address(collateral));
        uint256 covered = BID * PRICE / 1e18;
        purchase.mint(address(locker), BID);
        collateral.mint(address(this), covered);
        collateral.approve(address(locker), covered);

        bool accepted = locker.lockBid(BID, PRICE, covered);

        assertTrue(accepted, "covered bid accepted");
        assertEq(purchase.balanceOf(address(this)), BID, "principal released");
        assertEq(purchase.balanceOf(address(locker)), 0, "locker paid");
        assertEq(collateral.balanceOf(address(locker)), covered, "collateral locked");
        assertEq(collateral.balanceOf(address(this)), 0, "bidder posted collateral");
        assertEq(locker.released(), BID, "released");
        assertTrue(locker.acceptedBid(), "accepted flag");
        emit log_named_uint("principal released", purchase.balanceOf(address(this)));
        emit log_named_uint("collateral locked", collateral.balanceOf(address(locker)));
    }

    /// The same 1000 collateral at price 2 is refused by the locker itself: it
    /// returns false, refunds the collateral, and keeps the purchase tokens.
    function test_patched_shortfallRefundsCollateral() public {
        Erc20 collateral = new Erc20("COLL");
        Erc20 purchase = new Erc20("PURCHASE");
        TermPriceOracle oracle = new TermPriceOracle();
        TermAuctionBidLocker locker = new TermAuctionBidLocker(oracle, address(purchase), address(collateral));
        purchase.mint(address(locker), BID);
        collateral.mint(address(this), COLLATERAL);
        collateral.approve(address(locker), COLLATERAL);

        bool accepted = locker.lockBid(BID, PRICE, COLLATERAL);

        assertFalse(accepted, "undercollateralized bid rejected");
        assertEq(purchase.balanceOf(address(this)), 0, "no principal");
        assertEq(purchase.balanceOf(address(locker)), BID, "principal stays");
        assertEq(collateral.balanceOf(address(this)), COLLATERAL, "collateral refunded");
        assertEq(collateral.balanceOf(address(locker)), 0, "locker holds no collateral");
        assertEq(locker.released(), 0, "nothing released");
        assertFalse(locker.acceptedBid(), "not accepted");
        emit log_named_uint("priced repurchase", BID * PRICE / 1e18);
        emit log_named_uint("principal stays", purchase.balanceOf(address(locker)));
        emit log_named_uint("collateral refunded", collateral.balanceOf(address(this)));
    }
}
