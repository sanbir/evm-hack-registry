// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.4;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Booster.buy() sends
// the coupon payment to admin instead of address(this), the fix Buffer shipped
// in PR #8 (commit ab87868). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/55633-h-01-payments-for-coupons-to-booster-are-irretrievable-0x52.sol";

// Patch verification for finding 55633 (coupon payments trapped in Booster).
// The control (the payment is trapped on the original code) is the PoC's own
// test, test/55633-h-01-payments-for-coupons-to-booster-are-irretrievable-0x52_exp.sol.
//
// Run offline: forge test --offline -vv
contract BoosterPatchTest is Test {
    uint256 constant COUPON_PRICE = 5_000e18;

    /// Same attack, patched Booster: the payment never lands in the Booster, so
    /// the PoC's harm assertion reverts and the Booster holds 0 PAY.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Booster booster = exploit.booster();
        PaymentToken token = exploit.token();

        vm.expectRevert(bytes("payment did not land in booster"));
        exploit.run();

        assertEq(token.balanceOf(address(booster)), 0, "booster holds no coupon payment");
        emit log_named_decimal_uint("PAY held by Booster after patched run", token.balanceOf(address(booster)), 18);
    }

    /// An honest buyer can still purchase a coupon: the boost is credited and
    /// the fee arrives at admin, who can move it.
    function test_patched_buySendsPaymentToAdmin() public {
        TraderNFTStub nft = new TraderNFTStub();
        Booster booster = new Booster(address(nft));
        PaymentToken token = new PaymentToken();
        booster.setPrice(COUPON_PRICE);

        address user = makeAddr("user");
        token.mint(user, COUPON_PRICE);
        vm.prank(user);
        token.approve(address(booster), type(uint256).max);

        vm.prank(user);
        booster.buy(address(token), 1);

        assertEq(token.balanceOf(user), 0, "user paid full coupon price");
        assertEq(token.balanceOf(address(this)), COUPON_PRICE, "admin received the payment");
        assertEq(token.balanceOf(address(booster)), 0, "booster holds nothing");
        (uint256 totalBoostTrades, ) = booster.userBoostTrades(address(token), user);
        assertEq(totalBoostTrades, booster.MAX_TRADES_PER_BOOST(), "boost credited");

        token.transfer(user, COUPON_PRICE);
        assertEq(token.balanceOf(user), COUPON_PRICE, "admin can move the fee");
        emit log_named_decimal_uint("PAY received by admin", COUPON_PRICE, 18);
    }
}
