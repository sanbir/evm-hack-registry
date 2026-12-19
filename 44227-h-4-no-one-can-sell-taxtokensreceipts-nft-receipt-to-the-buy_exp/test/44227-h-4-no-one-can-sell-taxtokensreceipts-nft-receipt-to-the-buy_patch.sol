// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TaxTokensReceipt.transferFrom
// also accepts registry.isBuyOrderLegit on from or to, the mitigation in Sherlock issue 560.
// Everything else is the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/44227-h-4-no-one-can-sell-taxtokensreceipts-nft-receipt-to-the-buy.sol";

// Patch verification for finding 44227 (TaxTokensReceipt cannot be sold into a buy order).
// The control (the sale reverts on the original code) is the PoC's own test,
// test/44227-h-4-no-one-can-sell-taxtokensreceipts-nft-receipt-to-the-buy_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44227PatchTest is Test {
    /// Same run, patched receipt: sellNFT succeeds, so the exploit's require(saleReverted)
    /// reverts with "sale succeeded". Replaying the sale on the same contracts pays Alice.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("sale succeeded"));
        e.run();

        TaxTokensReceipt receipt = e.receipt();
        BuyOrder buyOrder = e.buyOrder();
        Cash cash = e.cash();
        Registry registry = e.registry();
        Seller alice = e.alice();

        receipt.mint(address(alice), 1);
        cash.mint(address(buyOrder), 1000 ether);
        registry.markBorrow(address(0xB0B));
        registry.markLend(address(0xB0C));
        registry.markLoan(address(0xB0D));

        alice.sell(buyOrder, 1);

        assertEq(cash.balanceOf(address(alice)), 1000 ether, "alice paid");
        assertEq(cash.balanceOf(address(buyOrder)), 0, "escrow released");
        assertEq(receipt.ownerOf(1), address(buyOrder), "receipt sold");
        assertFalse(e.saleReverted(), "run rolled back");
    }

    /// An ordinary seller who is not a loan, borrow order, or lend order can fill a
    /// buy order. Transfers with no Debita party on either side still revert.
    function test_patched_sellerCanFillBuyOrder() public {
        Cash cash = new Cash();
        Registry registry = new Registry();
        TaxTokensReceipt receipt = new TaxTokensReceipt(registry);
        BuyOrder buyOrder = new BuyOrder(cash, address(receipt));
        address alice = address(uint160(0xA11CE));

        receipt.mint(alice, 7);
        cash.mint(address(buyOrder), 1000 ether);
        assertFalse(registry.isSenderALoan(alice), "alice is not a loan");
        assertTrue(registry.isBuyOrderLegit(address(buyOrder)), "order marked legit");

        vm.prank(alice);
        buyOrder.sellNFT(7);

        assertEq(cash.balanceOf(alice), 1000 ether, "paid");
        assertEq(receipt.ownerOf(7), address(buyOrder), "sold");
        assertEq(cash.balanceOf(address(buyOrder)), 0, "escrow empty");

        receipt.mint(alice, 8);
        vm.expectRevert(bytes("TaxTokensReceipts: Debita not involved"));
        receipt.transferFrom(alice, address(0xBEEF), 8);
        assertEq(receipt.ownerOf(8), alice, "unrelated transfer blocked");
    }
}
