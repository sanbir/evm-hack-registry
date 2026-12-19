// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): cancel() reverts
// when the order is already filled, the check Putty shipped in commit 71780c5
// (filledBy stands in for _ownerOf in this reduction). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/42730-h-02-acceptcounteroffer-may-result-in-both-orders-being-fill.sol";

// Patch verification for finding 42730 (acceptCounterOffer fills both orders).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42730-h-02-acceptcounteroffer-may-result-in-both-orders-being-fill_exp.sol.
//
// Run offline: forge test --offline -vv
contract PuttyDoubleFillPatchTest is Test {
    /// Same attack, patched PuttyV2: after the frontrun fill, cancel inside
    /// acceptCounterOffer reverts, so the counter order is not filled.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token = e.token();
        PuttyV2 putty = e.putty();

        assertEq(token.balanceOf(address(e)), 200e18, "setup: maker holds both order sizes");
        assertEq(token.balanceOf(address(putty)), 0, "setup: nothing escrowed");
        assertEq(putty.filledCount(), 0, "setup: no fills");

        vm.expectRevert(bytes("Order already filled"));
        e.run();

        // run() rolled back: neither order stays filled and the maker is not
        // twice leveraged.
        assertEq(putty.filledCount(), 0, "no fill stuck");
        assertEq(token.balanceOf(address(putty)), 0, "putty holds no collateral");
        assertEq(token.balanceOf(address(e)), 200e18, "maker keeps both order sizes");
        (address origMaker, address origAsset, uint256 origAmt, bool origCall) = e.originalOrder();
        (address ctrMaker, address ctrAsset, uint256 ctrAmt, bool ctrCall) = e.counterOrder();
        PuttyV2.Order memory original =
            PuttyV2.Order({maker: origMaker, baseAsset: origAsset, baseAmount: origAmt, isCall: origCall});
        PuttyV2.Order memory counter =
            PuttyV2.Order({maker: ctrMaker, baseAsset: ctrAsset, baseAmount: ctrAmt, isCall: ctrCall});
        assertFalse(putty.isFilled(putty.hashOrder(original)), "original not filled");
        assertFalse(putty.isFilled(putty.hashOrder(counter)), "counter not filled");
    }

    /// Honest flows still work: an unfilled order can be cancelled, a fill still
    /// escrows collateral, acceptCounterOffer still replaces an unfilled original,
    /// and cancel after a fill reverts.
    function test_patched_cancelFillAndAcceptCounterOfferStillWork() public {
        MockERC20 token = new MockERC20();
        PuttyV2 putty = new PuttyV2();
        token.mint(address(this), 300e18);
        token.approve(address(putty), type(uint256).max);

        PuttyV2.Order memory unused =
            PuttyV2.Order({maker: address(this), baseAsset: address(token), baseAmount: 100e18, isCall: true});
        putty.cancel(unused);
        assertTrue(putty.cancelledOrders(putty.hashOrder(unused)), "unfilled order cancelled");

        PuttyV2.Order memory fillable =
            PuttyV2.Order({maker: address(this), baseAsset: address(token), baseAmount: 50e18, isCall: true});
        putty.fillOrder(fillable);
        assertTrue(putty.isFilled(putty.hashOrder(fillable)), "fill recorded");
        assertEq(putty.filledBy(putty.hashOrder(fillable)), address(this), "filler recorded");
        assertEq(token.balanceOf(address(putty)), 50e18, "fill escrowed collateral");
        assertEq(putty.filledCount(), 1, "one fill");

        vm.expectRevert(bytes("Order already filled"));
        putty.cancel(fillable);

        PuttyV2.Order memory original =
            PuttyV2.Order({maker: address(this), baseAsset: address(token), baseAmount: 70e18, isCall: false});
        PuttyV2.Order memory counter =
            PuttyV2.Order({maker: address(this), baseAsset: address(token), baseAmount: 80e18, isCall: false});

        putty.acceptCounterOffer(counter, original);
        assertTrue(putty.cancelledOrders(putty.hashOrder(original)), "original cancelled");
        assertFalse(putty.isFilled(putty.hashOrder(original)), "original not filled");
        assertTrue(putty.isFilled(putty.hashOrder(counter)), "counter filled");
        assertEq(putty.filledCount(), 2, "fillable plus counter");
        assertEq(token.balanceOf(address(putty)), 130e18, "50 + 80 escrowed");
        assertEq(token.balanceOf(address(this)), 170e18, "maker posted only the filled amounts");
    }
}
