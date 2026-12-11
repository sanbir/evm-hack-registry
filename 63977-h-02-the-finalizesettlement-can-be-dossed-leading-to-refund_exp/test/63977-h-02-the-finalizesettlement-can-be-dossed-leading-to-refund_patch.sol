// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): HarTokenSale.finalizeSettlement
// checks `curBalance + safetyBuffer >= totalRefund` instead of `==`, the Shieldify
// recommendation. Everything else is byte-for-byte the vulnerable file, including the
// Attacker, the Exploit and the run it performs.
import {
    Exploit,
    HarTokenSale,
    MiniToken,
    Attacker,
    IERC20
} from "../patch/src/test/63977-h-02-the-finalizesettlement-can-be-dossed-leading-to-refund.sol";

// Patch verification for finding 63977 (H-02, Harmonix HarTokenSale.finalizeSettlement DoS).
// The control (the dust transfer DoSes finalization on the original code) is the PoC's own
// test, test/63977-h-02-the-finalizesettlement-can-be-dossed-leading-to-refund_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63977PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant USER = 0x0000000000000000000000000000000000000B0b;

    uint256 internal constant TOTAL_COMMITTED = 1_000_000 ether;
    uint256 internal constant TOTAL_ACCEPTED = 400_000 ether;
    uint256 internal constant SAFETY_BUFFER = 1000;
    uint256 internal constant USER_REFUND = 100_000 ether;

    /// Same run, patched sale: the 1-wei dust no longer breaks the balance check, so the
    /// owner's finalizeSettlement succeeds and the run's assertion that it was DoSed fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("expected finalizeSettlement DoS"));
        e.run();

        // The run was rolled back: nothing recorded as frozen at the sink.
        assertEq(e.markerAddr(), address(0), "run rolled back");

        // Rebuild the exploit's exact state outside the reverting run and check the harm:
        // sale funded to totalRefund - buffer, attacker donates 1 wei, owner finalizes.
        MiniToken pt = new MiniToken("Purchase", "PUR");
        HarTokenSale sale = new HarTokenSale(address(pt)); // this test == owner
        sale.configure(TOTAL_COMMITTED, TOTAL_ACCEPTED);
        sale.setRefundOwed(USER, USER_REFUND);
        uint256 funded = (TOTAL_COMMITTED - TOTAL_ACCEPTED) - SAFETY_BUFFER;
        pt.mint(address(sale), funded);

        Attacker atk = new Attacker();
        pt.mint(address(atk), 1);
        atk.grief(IERC20(address(pt)), address(sale), 1);
        assertEq(pt.balanceOf(address(sale)), funded + 1, "dust lodged in the sale");

        sale.finalizeSettlement();
        assertTrue(sale.settlementFinalized(), "settlement finalizes despite the dust");

        // Refunds are claimable: the user gets the full 100,000 PUR.
        vm.prank(USER);
        sale.claimRefund();
        assertEq(pt.balanceOf(USER), USER_REFUND, "user refunded");
        assertEq(pt.balanceOf(address(sale)), funded + 1 - USER_REFUND, "rest of the pool stays for other claimants");
        console2.log("refund paid to user", pt.balanceOf(USER));
    }

    /// The patched check still enforces what it is for: the sale must hold the refund pool
    /// (up to the 1000-wei buffer) before settlement can close. Exact funding and any surplus
    /// pass; a shortfall larger than the buffer still reverts.
    function test_patched_settlementStillRequiresRefundPool() public {
        uint256 totalRefund = TOTAL_COMMITTED - TOTAL_ACCEPTED;

        // Underfunded by buffer + 1 wei: still rejected.
        MiniToken pt1 = new MiniToken("Purchase", "PUR");
        HarTokenSale short_ = new HarTokenSale(address(pt1));
        short_.configure(TOTAL_COMMITTED, TOTAL_ACCEPTED);
        pt1.mint(address(short_), totalRefund - SAFETY_BUFFER - 1);
        vm.expectRevert(bytes("Settlement: total refund not matched"));
        short_.finalizeSettlement();
        assertFalse(short_.settlementFinalized(), "underfunded sale stays open");

        // Exactly totalRefund - buffer (the honest path the original allowed): finalizes.
        MiniToken pt2 = new MiniToken("Purchase", "PUR");
        HarTokenSale exact = new HarTokenSale(address(pt2));
        exact.configure(TOTAL_COMMITTED, TOTAL_ACCEPTED);
        pt2.mint(address(exact), totalRefund - SAFETY_BUFFER);
        exact.finalizeSettlement();
        assertTrue(exact.settlementFinalized(), "exact funding finalizes");

        // A large surplus (e.g. a 1,000 PUR donation): finalizes, and a second call is rejected.
        MiniToken pt3 = new MiniToken("Purchase", "PUR");
        HarTokenSale surplus = new HarTokenSale(address(pt3));
        surplus.configure(TOTAL_COMMITTED, TOTAL_ACCEPTED);
        surplus.setRefundOwed(USER, USER_REFUND);
        pt3.mint(address(surplus), totalRefund + 1_000 ether);
        surplus.finalizeSettlement();
        assertTrue(surplus.settlementFinalized(), "surplus finalizes");
        vm.expectRevert(bytes("Settlement: finalized"));
        surplus.finalizeSettlement();

        vm.prank(USER);
        surplus.claimRefund();
        assertEq(pt3.balanceOf(USER), USER_REFUND, "refund paid");

        // Only the owner can finalize.
        MiniToken pt4 = new MiniToken("Purchase", "PUR");
        HarTokenSale other = new HarTokenSale(address(pt4));
        other.configure(TOTAL_COMMITTED, TOTAL_ACCEPTED);
        pt4.mint(address(other), totalRefund);
        vm.prank(USER);
        vm.expectRevert(bytes("not owner"));
        other.finalizeSettlement();
    }
}
