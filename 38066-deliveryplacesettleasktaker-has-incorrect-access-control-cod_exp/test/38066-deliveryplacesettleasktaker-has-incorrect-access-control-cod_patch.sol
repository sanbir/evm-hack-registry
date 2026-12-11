// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DeliveryPlace.settleAskTaker's
// AskSettling branch checks `_msgSender() != stockInfo.authority` instead of
// `offerInfo.authority`, as the finding recommends. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/38066-deliveryplacesettleasktaker-has-incorrect-access-control-cod.sol";

// Patch verification for finding 38066 (Tadle DeliveryPlace.settleAskTaker checks the
// offer's authority instead of the stock's authority).
// The control (the rightful stock authority is blocked and the offer authority settles on
// the original code) is the PoC's own test,
// test/38066-deliveryplacesettleasktaker-has-incorrect-access-control-cod_exp.sol.
//
// Run offline: forge test --offline -vv
contract SettleAskTakerAccessControlPatchTest is Test {
    uint256 internal constant AMOUNT = 1000 * 1e16; // POINTS * TOKEN_PER_POINT = 10e18

    /// Same run, patched DeliveryPlace: the rightful stock authority's settlement now goes
    /// through, so the exploit's check that it was blocked fails and the run reverts. On the
    /// same state the offer's authority is refused and the stock authority settles.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DeliveryPlace dp = e.deliveryPlace();
        MockToken tok = e.pointToken();
        TokenManager tm = e.tokenManager();
        Actor stockOwner = e.stockOwner();
        Actor offerOwner = e.offerOwner();
        address stock = e.stockAddr();

        vm.expectRevert(bytes("harm not demonstrated: rightful stock authority was NOT blocked"));
        e.run();

        // The run was rolled back: the stock is still open, nobody paid in.
        (, StockStatus st,,,) = dp.stockInfoMap(stock);
        assertEq(uint8(st), uint8(StockStatus.Initialized), "stock still open");
        assertEq(tok.balanceOf(address(tm)), 0, "nothing tilled in");
        assertEq(tok.balanceOf(address(stockOwner)), AMOUNT, "stock owner untouched");
        assertEq(tok.balanceOf(address(offerOwner)), AMOUNT, "offer owner untouched");

        // Same state, same calls: the offer's original authority is now refused...
        stockOwner.approveToken(tok, address(tm), type(uint256).max);
        offerOwner.approveToken(tok, address(tm), type(uint256).max);
        assertFalse(offerOwner.trySettle(dp, stock, 1000), "offer authority must be refused");
        (, st,,,) = dp.stockInfoMap(stock);
        assertEq(uint8(st), uint8(StockStatus.Initialized), "wrong caller did not settle");
        assertEq(tok.balanceOf(address(offerOwner)), AMOUNT, "offer owner paid nothing");

        // ...and the rightful stock authority settles its own stock.
        assertTrue(stockOwner.trySettle(dp, stock, 1000), "stock authority must settle");
        (, st,,,) = dp.stockInfoMap(stock);
        assertEq(uint8(st), uint8(StockStatus.Finished), "settled by the stock authority");
        assertEq(tok.balanceOf(address(stockOwner)), 0, "stock owner delivered the points");
        assertEq(tok.balanceOf(address(tm)), AMOUNT, "points in TokenManager");
        assertEq(
            tm.userTokenBalanceMap(address(offerOwner), address(tok), 0), AMOUNT, "buyer (offer authority) credited"
        );
        console2.log("points delivered by the stock authority");
        console2.log(AMOUNT);
    }

    /// The patched check still serves honest users: the stock authority can settle a
    /// partial amount, the offer maker is credited, a third party is refused, and the
    /// stock can only be settled once.
    function test_patched_stockAuthoritySettles() public {
        MockToken tok = new MockToken();
        TokenManager tm = new TokenManager();
        DeliveryPlace dp = new DeliveryPlace(tm);
        Actor seller = new Actor();
        Actor buyer = new Actor();
        Actor stranger = new Actor();

        address stock = address(0x1001);
        address offer = address(0x2002);
        dp.setup(stock, offer, address(seller), address(buyer), 500, address(tok), 1e16);
        tok.mint(address(seller), 500 * 1e16);
        tok.mint(address(stranger), 500 * 1e16);
        seller.approveToken(tok, address(tm), type(uint256).max);
        stranger.approveToken(tok, address(tm), type(uint256).max);

        assertFalse(stranger.trySettle(dp, stock, 300), "third party refused");
        assertFalse(seller.trySettle(dp, stock, 501), "cannot settle more than the stock's points");

        assertTrue(seller.trySettle(dp, stock, 300), "stock authority settles 300 points");
        (, StockStatus st,,,) = dp.stockInfoMap(stock);
        assertEq(uint8(st), uint8(StockStatus.Finished), "finished");
        assertEq(tok.balanceOf(address(seller)), 200 * 1e16, "seller paid 300 points");
        assertEq(tok.balanceOf(address(tm)), 300 * 1e16, "TokenManager holds them");
        assertEq(tm.userTokenBalanceMap(address(buyer), address(tok), 0), 300 * 1e16, "buyer credited");
        assertEq(tok.balanceOf(address(stranger)), 500 * 1e16, "stranger untouched");

        assertFalse(seller.trySettle(dp, stock, 1), "no second settlement");
    }

    /// The PoC's own control case (stock and offer authority are the same address) still
    /// settles on the patched code.
    function test_patched_sameAddressStillSettles() public {
        MockToken tok = new MockToken();
        TokenManager tm = new TokenManager();
        Actor same = new Actor();
        address stock2 = address(0x3003);
        address offer2 = address(0x4004);
        DeliveryPlace dp2 = new DeliveryPlace(tm);
        dp2.setup(stock2, offer2, address(same), address(same), 100, address(tok), 1e16);
        tok.mint(address(same), 100 * 1e16);
        same.approveToken(tok, address(tm), type(uint256).max);
        assertTrue(same.trySettle(dp2, stock2, 100), "same-address settle");
        assertEq(tm.userTokenBalanceMap(address(same), address(tok), 0), 100 * 1e16, "credited");
    }
}
