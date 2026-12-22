// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): a redeem order no longer locks in
// the asset amount at creation; finalizeRedeem() prices the escrowed shares at fill time, as
// YuzuUSD's shipped fix does. Everything else is byte-for-byte the vulnerable file, including
// the Exploit.
import "../patch/src/test/62756-h-01-pending-withdrawals-in-yuzuilp-contract-are-not-conside.sol";

// Patch verification for finding 62756 (pending redeem orders lose their pending-window yield).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62756-h-01-pending-withdrawals-in-yuzuilp-contract-are-not-conside_exp.sol.
//
// Run offline: cd 62756-h-01-pending-withdrawals-in-yuzuilp-contract-are-not-conside_exp && forge test --offline -vv
contract PendingWithdrawalYieldPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant WITHDRAWER = 0x000000000000000000000000000000000000aaaa;
    address internal constant REMAINING = 0x000000000000000000000000000000000000BbBB;

    uint256 internal constant DEPOSIT = 100 ether;

    /// Same attack, patched vault: the withdrawer is paid the fill-time value of the escrowed
    /// shares (150), so there is no shortfall and the Exploit's harm check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("no shortfall -> no harm"));
        e.run();

        // The run is rolled back: no lost yield recorded, nothing at the sink.
        assertEq(e.lostYield(), 0, "no lost yield");
        assertEq(e.withdrawerPayout(), 0, "run fully rolled back");
        assertEq(e.markerAddr(), address(0), "no marker deployed");
    }

    /// The same scenario step by step outside the Exploit: A is paid the full pro-rata 150
    /// (principal + the 50 of yield its pending shares earned), B keeps exactly its fair 150.
    function test_patched_pendingOrderKeepsItsYield() public {
        MiniToken assetToken = new MiniToken("Yuzu USD", "yUSD");
        YuzuOrderBook vault = new YuzuOrderBook(address(assetToken));

        assetToken.mint(address(this), DEPOSIT * 2);
        assetToken.approve(address(vault), type(uint256).max);
        vault.deposit(DEPOSIT, WITHDRAWER);
        vault.deposit(DEPOSIT, REMAINING);

        (uint256 orderId, uint256 quote) = vault.createRedeemOrder(100 ether, WITHDRAWER, WITHDRAWER);
        assertEq(quote, 100 ether, "creation-time quote");
        (,,, uint256 recorded,) = vault.orders(orderId);
        assertEq(recorded, 0, "no asset amount locked in at creation");

        assetToken.mint(address(vault), 100 ether); // yield accrues while the order is pending

        uint256 payout = vault.finalizeRedeem(orderId);
        emit log_named_decimal_uint("withdrawer payout", payout, 18);

        assertEq(payout, 150 ether, "withdrawer paid principal + pending-window yield");
        assertEq(assetToken.balanceOf(WITHDRAWER), 150 ether, "withdrawer received 150");
        (,,, uint256 paid, bool finalized) = vault.orders(orderId);
        assertEq(paid, 150 ether, "order records the amount paid");
        assertTrue(finalized, "order finalized");

        uint256 bRedeemable = vault.convertToAssets(vault.balanceOf(REMAINING));
        emit log_named_decimal_uint("remaining holder redeemable", bRedeemable, 18);
        assertEq(bRedeemable, 150 ether, "remaining holder keeps only its fair share");
        assertEq(assetToken.balanceOf(address(vault)), 150 ether, "vault holds exactly B's 150");
    }

    /// Ordinary flows still work: with no yield the withdrawer gets exactly its deposit back,
    /// a later depositor is minted at the current price, and an order larger than the owner's
    /// balance still reverts.
    function test_patched_depositsAndRedeemOrdersStillWork() public {
        MiniToken assetToken = new MiniToken("Yuzu USD", "yUSD");
        YuzuOrderBook vault = new YuzuOrderBook(address(assetToken));

        assetToken.mint(address(this), 300 ether);
        assetToken.approve(address(vault), type(uint256).max);
        vault.deposit(DEPOSIT, WITHDRAWER);

        // No yield: redeeming all shares returns exactly the deposit.
        (uint256 id0,) = vault.createRedeemOrder(100 ether, WITHDRAWER, WITHDRAWER);
        assertEq(vault.balanceOf(WITHDRAWER), 0, "shares moved to escrow");
        assertEq(vault.totalSupply(), 100 ether, "escrowed shares counted until filled");
        assertEq(vault.finalizeRedeem(id0), 100 ether, "no-yield order pays the deposit");
        assertEq(vault.totalSupply(), 0, "escrowed shares burned on fill");
        vm.expectRevert(bytes("finalized"));
        vault.finalizeRedeem(id0);

        // Fresh deposits, then yield, then a partial redeem at the new price.
        vault.deposit(DEPOSIT, WITHDRAWER); // 100 shares at 1:1
        assetToken.mint(address(vault), 100 ether); // price 2.0
        assertEq(vault.deposit(DEPOSIT, REMAINING), 50 ether, "later deposit minted at the current price");

        (uint256 id1,) = vault.createRedeemOrder(40 ether, WITHDRAWER, WITHDRAWER);
        assertEq(vault.finalizeRedeem(id1), 80 ether, "40 shares at price 2.0");
        assertEq(vault.convertToAssets(vault.balanceOf(WITHDRAWER)), 120 ether, "rest of A's position intact");
        assertEq(vault.convertToAssets(vault.balanceOf(REMAINING)), 100 ether, "B's position intact");

        vm.expectRevert(abi.encodeWithSelector(YuzuOrderBook.ExceededMaxRedeemOrder.selector, REMAINING, 51 ether, 50 ether));
        vault.createRedeemOrder(51 ether, REMAINING, REMAINING);
    }
}
