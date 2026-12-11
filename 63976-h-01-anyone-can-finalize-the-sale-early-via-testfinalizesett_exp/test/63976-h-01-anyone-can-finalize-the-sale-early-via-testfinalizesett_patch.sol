// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the leftover test hook
// testFinalizeSettlement() is removed from HarTokenSale, as Shieldify recommended for
// H-01 (Harmonix marked it Fixed). The Exploit sends the same calldata as before (it
// reaches the old selector through IHarTokenSaleV1, because the patched sale no longer
// has the function).
import {
    Exploit,
    HarTokenSale,
    MiniToken,
    Buyer
} from "../patch/src/test/63976-h-01-anyone-can-finalize-the-sale-early-via-testfinalizesett.sol";

// Patch verification for finding 63976 (anyone can finalize the sale early via
// testFinalizeSettlement()). The control (the attack succeeds on the original code) is
// the PoC's own test, test/63976-h-01-anyone-can-finalize-the-sale-early-via-testfinalizesett_exp.sol.
//
// Run offline: forge test --offline -vv
contract AnyoneCanFinalizeSaleEarlyPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    uint256 internal constant PURCHASE_AMOUNT = 1000 ether;

    /// Same attack, patched sale: the finalize call hits no function and reverts with
    /// empty data, so run() reverts. The sale is never frozen and nothing is marked at
    /// the sink.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes(""));
        e.run();

        assertFalse(e.settlementFinalizedFlag(), "settlement not finalized");
        assertFalse(e.bobPurchaseBlocked(), "fresh buyer not frozen out");
        assertFalse(e.alicePurchaseBlocked(), "existing buyer not frozen out");
        assertEq(e.blockedAmount(), 0, "no blocked payment");
        assertEq(e.sinkMarkerBalance(), 0, "nothing marked at the sink");
        assertEq(e.markerAddr(), address(0), "marker never survives the revert");
    }

    /// The same steps outside the Exploit, on a live patched sale: an outside account's
    /// testFinalizeSettlement() call fails, the flag stays false and both buyers can keep
    /// purchasing.
    function test_patched_outsiderCannotFreezeSale() public {
        MiniToken pay = new MiniToken("Payment", "PAY");
        HarTokenSale sale = new HarTokenSale(address(pay));
        Buyer alice = new Buyer(pay, address(sale));
        Buyer bob = new Buyer(pay, address(sale));
        pay.mint(address(alice), 2 * PURCHASE_AMOUNT);
        pay.mint(address(bob), PURCHASE_AMOUNT);
        alice.approveAll();
        bob.approveAll();

        alice.purchase(PURCHASE_AMOUNT);

        vm.prank(ATTACKER);
        (bool ok, bytes memory ret) = address(sale).call(abi.encodeWithSignature("testFinalizeSettlement()"));
        assertFalse(ok, "old public finalize hook is gone");
        assertEq(ret.length, 0, "no function matches: empty revert data");
        assertFalse(sale.settlementFinalized(), "settlement not finalized by an outsider");

        assertTrue(bob.tryPurchase(PURCHASE_AMOUNT), "fresh buyer can still purchase");
        assertTrue(alice.tryPurchase(PURCHASE_AMOUNT), "existing buyer can still purchase");
        assertEq(sale.accepted(address(bob)), PURCHASE_AMOUNT, "bob's allocation recorded");
        assertEq(sale.accepted(address(alice)), 2 * PURCHASE_AMOUNT, "alice's allocation recorded");
        assertEq(sale.totalAccepted(), 3 * PURCHASE_AMOUNT, "total accepted");
        assertEq(pay.balanceOf(address(sale)), 3 * PURCHASE_AMOUNT, "sale holds the payments");
    }

    /// purchase() still works as before: it records allocations, pulls the payment and
    /// rejects a zero amount.
    function test_patched_purchaseStillWorks() public {
        MiniToken pay = new MiniToken("Payment", "PAY");
        HarTokenSale sale = new HarTokenSale(address(pay));
        Buyer alice = new Buyer(pay, address(sale));
        pay.mint(address(alice), PURCHASE_AMOUNT);
        alice.approveAll();

        alice.purchase(400 ether);
        alice.purchase(600 ether);
        assertEq(sale.accepted(address(alice)), PURCHASE_AMOUNT, "allocations add up");
        assertEq(sale.totalAccepted(), PURCHASE_AMOUNT, "total accepted");
        assertEq(pay.balanceOf(address(alice)), 0, "buyer paid");
        assertEq(pay.balanceOf(address(sale)), PURCHASE_AMOUNT, "sale received the payment");
        assertEq(sale.owner(), address(this), "deployer is owner");

        vm.expectRevert(bytes("Sale: zero amount"));
        alice.purchase(0);
    }
}
