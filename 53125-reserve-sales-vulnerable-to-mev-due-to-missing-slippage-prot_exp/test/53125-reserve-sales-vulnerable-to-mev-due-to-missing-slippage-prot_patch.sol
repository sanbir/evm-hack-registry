// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: _sellDsReserve quotes amountOutMin from the pool recorded at
// fundReserve, instead of passing 0. The control is the PoC's own test.
import "../patch/src/test/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot.sol";

// Patch verification for finding 53125 (reserve sales with amountOutMin = 0).
// Run offline: forge test --offline -vv
contract ReserveMevPatchTest is Test {
    /// Same attack, patched router: the sandwiched reserve sale is below the
    /// recorded-pool floor, so run() reverts and the dump is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FlashSwapRouter router = e.router();
        MockAMM amm = e.amm();
        MockRA ra = e.ra();
        Attacker attacker = e.attacker();

        uint256 fair = e.fairProfit();
        emit log_named_decimal_uint("fair reserve-sale RA", fair, 18);
        assertEq(fair, 9090909090909090909, "fair quote on 100/100");
        assertEq(router.dsReserve(), 10 ether, "reserve funded");
        assertEq(router.refReserveRa(), 100 ether, "ref RA");
        assertEq(router.refReserveDs(), 100 ether, "ref DS");
        assertEq(amm.reserveRa(), 100 ether, "pool RA");
        assertEq(amm.reserveDs(), 100 ether, "pool DS");

        vm.expectRevert(bytes("InsufficientOutputAmount"));
        e.run();

        assertEq(router.dsReserve(), 10 ether, "reserve kept");
        assertEq(router.lpProfitRa(), 0, "no LP profit booked");
        assertEq(router.lastReserveSaleProfit(), 0, "no sale profit");
        assertEq(ra.balanceOf(address(attacker)), 0, "attacker extracted nothing");
        assertEq(amm.reserveRa(), 100 ether, "pool RA restored");
        assertEq(amm.reserveDs(), 100 ether, "pool DS restored");
        assertEq(router.refReserveRa(), 100 ether, "ref RA unchanged");
        assertEq(router.refReserveDs(), 100 ether, "ref DS unchanged");
    }

    /// An honest user swap with no dump still sells the reserve at the fair quote.
    function test_patched_honestReserveSalePaysFairRa() public {
        MockRA ra = new MockRA();
        MockDS ds = new MockDS();
        MockAMM amm = new MockAMM(ra, ds);
        FlashSwapRouter router = new FlashSwapRouter(amm, ra, ds);

        amm.seed(100 ether, 100 ether);
        ds.mint(address(this), 10 ether);
        router.fundReserve(10 ether);

        uint256 fair = amm.getAmountOutDsForRa(10 ether);
        ra.mint(address(this), 1 ether);
        router.swapRaForDs(1 ether, 10 ether);

        emit log_named_decimal_uint("honest reserve-sale RA", router.lastReserveSaleProfit(), 18);
        assertEq(fair, 9090909090909090909, "fair quote");
        assertEq(router.lastReserveSaleProfit(), fair, "sale paid the fair RA");
        assertEq(router.lpProfitRa(), fair, "LP profit booked");
        // swapRaForDs also pulls the user's 1 RA in; the sale proceeds sit on top of that.
        assertEq(ra.balanceOf(address(router)), 1 ether + fair, "router holds user RA plus sale proceeds");
        assertEq(router.dsReserve(), 0, "reserve sold");
        assertEq(ds.balanceOf(address(this)), 1 ether, "user received DS");
        assertEq(amm.reserveDs(), 110 ether, "pool DS after sale");
        assertEq(router.refReserveDs(), 110 ether, "reference refreshed after sale");
    }
}
