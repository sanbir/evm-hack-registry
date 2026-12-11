// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DeliveryPlace.closeBidTaker()
// reverts with "Pre offer aborted" when the offer's abortOfferStatus is Aborted, the check
// the finding recommends. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/38089-missing-abort-status-check-allows-bid-taker-to-steal-users-f.sol";

// Patch verification for finding 38089 (closeBidTaker accepts an aborted offer).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38089-missing-abort-status-check-allows-bid-taker-to-steal-users-f_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38089PatchTest is Test {
    uint256 constant OTHER_IN = 1 ether;
    uint256 constant MAKER_IN = 0.012 ether;
    uint256 constant TAKER_IN = 0.005 ether;

    /// Same attack, patched DeliveryPlace: closeBidTaker() refuses the aborted offer, so
    /// run() reverts and no collateral premium leaves the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DeliveryPlace delivery = e.delivery();
        USDC usdc = e.usdc();
        PreMarkets pre = e.pre();

        vm.expectRevert(bytes("Pre offer aborted"));
        e.run();

        // The whole run is rolled back: nothing credited, nothing paid out.
        assertEq(usdc.balanceOf(address(e)), 0, "taker got nothing");
        assertEq(delivery.attackerCredit(), 0, "no credit booked");
        assertEq(delivery.userCollateralFee(), 0, "no collateral fee");
        assertFalse(delivery.closed(), "bid not closed");
        assertEq(delivery.pool(), OTHER_IN + MAKER_IN + TAKER_IN, "pool intact");
        assertEq(usdc.balanceOf(address(delivery)), OTHER_IN + MAKER_IN + TAKER_IN, "USDC intact");
        assertEq(uint8(pre.abortOfferStatus()), uint8(PreMarkets.AbortOfferStatus.Initialized), "abort rolled back");

        // The abort on its own still works; only the close is refused afterwards.
        vm.prank(address(e.maker()));
        pre.abortAskOffer();
        vm.expectRevert(bytes("Pre offer aborted"));
        delivery.closeBidTaker();
        assertEq(delivery.attackerCredit(), 0, "still no credit after a real abort");
    }

    /// An offer that was settled without an abort still closes: the taker is paid the
    /// collateral fee on the unsettled points and can withdraw it.
    function test_patched_settledOfferStillCloses() public {
        (USDC usdc, PreMarkets pre, DeliveryPlace delivery) = _deploy();

        // Model a normal settlement: offerStatus = Settled, abortOfferStatus = Initialized.
        // Both enums share slot 0 of PreMarkets (byte 0 and byte 1).
        vm.store(address(pre), bytes32(uint256(0)), bytes32(uint256(uint8(PreMarkets.OfferStatus.Settled))));
        assertEq(uint8(pre.offerStatus()), uint8(PreMarkets.OfferStatus.Settled), "settled");
        assertEq(uint8(pre.abortOfferStatus()), uint8(PreMarkets.AbortOfferStatus.Initialized), "not aborted");

        delivery.closeBidTaker();
        assertEq(delivery.userCollateralFee(), 0.006 ether, "collateral fee on 500 unsettled points");

        delivery.withdrawAttacker(address(0xBEEF));
        assertEq(usdc.balanceOf(address(0xBEEF)), 0.006 ether, "taker paid");
        assertEq(delivery.pool(), OTHER_IN + MAKER_IN + TAKER_IN - 0.006 ether, "pool debited once");

        delivery.withdrawOther();
        assertEq(usdc.balanceOf(address(0x0B0E)), OTHER_IN, "other user withdraws in full");
    }

    /// The original status check is unchanged: an offer that is neither settled nor
    /// aborted still cannot be closed.
    function test_patched_unsettledOfferStillRejected() public {
        (, , DeliveryPlace delivery) = _deploy();
        vm.expectRevert(bytes("InvalidOfferStatus"));
        delivery.closeBidTaker();
    }

    function _deploy() internal returns (USDC usdc, PreMarkets pre, DeliveryPlace delivery) {
        usdc = new USDC();
        pre = new PreMarkets();
        pre.seed(address(this), address(usdc));
        delivery = new DeliveryPlace(usdc, pre, address(0x0B0E));
        usdc.mint(address(delivery), OTHER_IN + MAKER_IN + TAKER_IN);
        delivery.fund(OTHER_IN + MAKER_IN + TAKER_IN, OTHER_IN);
    }
}
