// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DeliveryPlace.settleAskTaker
// requires _settledPoints == stockPoints before any token moves, as the report recommends
// ("revert the call immediately if the settlement is partial"). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/38062-taker-of-bid-offer-will-loss-assets-without-any-benefit-if-h.sol";

// Patch verification for finding 38062 (Tadle partial settleAskTaker).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38062-taker-of-bid-offer-will-loss-assets-without-any-benefit-if-h_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38062PatchTest is Test {
    /// Same attack, patched DeliveryPlace: the partial settle of 300 of 500 points
    /// reverts before tillIn, so the taker keeps its POINT and the collateral stays in escrow.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken usdc = e.usdc();
        MockToken point = e.point();
        address tm = address(e.tokenManager());
        address maker = address(e.maker());
        DeliveryPlace delivery = e.delivery();

        vm.expectRevert(bytes("partial settlement"));
        e.run();

        assertEq(point.balanceOf(address(e)), 100e18, "taker keeps its 100 POINT");
        assertEq(point.balanceOf(maker), 0, "no POINT reached the maker");
        assertEq(usdc.balanceOf(maker), 0, "maker got no collateral");
        assertEq(usdc.balanceOf(tm), 6e18, "6 USDC collateral still in escrow");
        assertEq(e.profit(), 0, "no profit");
        assertFalse(delivery.stockFinished(), "stock still open");
        assertEq(delivery.lastSettledPoints(), 0, "nothing settled");

        console.log("patched taker POINT", point.balanceOf(address(e)));
        console.log("patched maker USDC ", usdc.balanceOf(maker));
        console.log("patched escrow USDC", usdc.balanceOf(tm));
    }

    /// The patched function still serves an honest taker: after a rejected partial attempt
    /// the same stock settles in full (500 points), the maker receives 5 POINT and the
    /// taker receives its 6 USDC collateral back.
    function test_patched_fullSettlementReturnsCollateral() public {
        MockToken usdc = new MockToken("USD Coin", "USDC");
        MockToken point = new MockToken("Point", "POINT");
        TokenManager tm = new TokenManager(usdc, point);
        DeliveryPlace delivery = new DeliveryPlace(tm);
        BidMaker maker = new BidMaker();

        point.mint(address(this), 100e18);
        usdc.mint(address(tm), 6e18);
        delivery.configure(
            address(0xA11CE),
            address(0xBEEF),
            address(maker),
            address(this),
            address(usdc),
            address(point),
            0.01e18,
            12_000,
            500,
            5e18
        );
        point.approve(address(tm), type(uint256).max);

        vm.expectRevert(bytes("partial settlement"));
        delivery.settleAskTaker(address(0xBEEF), 300);
        assertEq(point.balanceOf(address(this)), 100e18, "partial attempt moved nothing");

        delivery.settleAskTaker(address(0xBEEF), 500);

        assertEq(point.balanceOf(address(this)), 95e18, "paid 5 POINT");
        assertEq(point.balanceOf(address(maker)), 5e18, "maker got the points");
        assertEq(usdc.balanceOf(address(this)), 6e18, "collateral returned to taker");
        assertEq(usdc.balanceOf(address(maker)), 0, "maker got no collateral");
        assertEq(delivery.lastSettledPoints(), 500, "full settlement recorded");
        assertTrue(delivery.stockFinished(), "stock closed");

        vm.expectRevert(bytes("finished"));
        delivery.settleAskTaker(address(0xBEEF), 500);

        console.log("full settle taker USDC", usdc.balanceOf(address(this)));
        console.log("full settle maker POINT", point.balanceOf(address(maker)));
    }
}
