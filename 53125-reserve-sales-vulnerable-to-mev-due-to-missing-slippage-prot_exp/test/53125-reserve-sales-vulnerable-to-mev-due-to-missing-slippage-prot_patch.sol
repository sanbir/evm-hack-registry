// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: _sellDsReserve passes a minOut quoted from a reference pool
// observed in an earlier block, less a 10% tolerance, instead of 0.
// The control is the PoC's own test.
import "../patch/src/test/53125-reserve-sales-vulnerable-to-mev-due-to-missing-slippage-prot.sol";

// Patch verification for finding 53125 (reserve sales with amountOutMin = 0).
// Run offline: forge test --offline -vv
contract ReserveMevPatchTest is Test {
    MockRA ra;
    MockDS ds;
    MockAMM amm;
    FlashSwapRouter router;

    function _deployFunded() internal {
        ra = new MockRA();
        ds = new MockDS();
        amm = new MockAMM(ra, ds);
        router = new FlashSwapRouter(amm, ra, ds);
        amm.seed(100 ether, 100 ether);
        ds.mint(address(this), 10 ether);
        router.fundReserve(10 ether);
    }

    function _floor(uint256 refRa, uint256 refDs, uint256 amount) internal view returns (uint256) {
        uint256 refOut = (refRa * amount) / (refDs + amount);
        return (refOut * (10_000 - router.MAX_RESERVE_SLIPPAGE_BPS())) / 10_000;
    }

    /// Same attack, patched router: the sandwiched reserve sale is below the
    /// reference floor, so run() reverts and the dump is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        router = e.router();
        amm = e.amm();
        ra = e.ra();
        Attacker attacker = e.attacker();

        uint256 fair = e.fairProfit();
        uint256 floor = _floor(100 ether, 100 ether, 10 ether);
        emit log_named_decimal_uint("fair reserve-sale RA", fair, 18);
        emit log_named_decimal_uint("floor (fair - 10%)", floor, 18);
        assertEq(fair, 9090909090909090909, "fair quote on 100/100");
        assertEq(floor, 8181818181818181818, "floor");
        assertEq(router.dsReserve(), 10 ether, "reserve funded");
        assertEq(router.refReserveRa(), 100 ether, "ref RA");
        assertEq(router.refReserveDs(), 100 ether, "ref DS");

        vm.expectRevert(bytes("InsufficientOutputAmount"));
        e.run();

        assertEq(router.dsReserve(), 10 ether, "reserve kept");
        assertEq(router.lpProfitRa(), 0, "no LP profit booked");
        assertEq(router.lastReserveSaleProfit(), 0, "no sale profit");
        assertEq(ra.balanceOf(address(attacker)), 0, "attacker extracted nothing");
        assertEq(amm.reserveRa(), 100 ether, "pool RA restored");
        assertEq(amm.reserveDs(), 100 ether, "pool DS restored");
    }

    /// The same sandwich one block later: the reference still comes from the
    /// earlier block, so the dump cannot lower the floor.
    function test_patched_exploitBlockedInLaterBlock() public {
        _deployFunded();
        vm.roll(block.number + 1);
        ds.mint(address(0xBEEF), 40 ether);
        vm.prank(address(0xBEEF));
        amm.dumpDs(40 ether);
        ra.mint(address(this), 1 ether);
        vm.expectRevert(bytes("InsufficientOutputAmount"));
        router.swapRaForDs(1 ether, 10 ether);
        assertEq(router.dsReserve(), 10 ether, "reserve kept");
        assertEq(router.lpProfitRa(), 0, "no LP profit booked");
    }

    /// An honest user swap with no dump still sells the reserve at the fair quote.
    function test_patched_honestReserveSalePaysFairRa() public {
        _deployFunded();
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
    }

    /// Ordinary third-party DS sales after fundReserve (0.01 DS, then 1 DS) do not
    /// block the next reserve-sale buy: the live quote stays inside the 10% tolerance.
    function test_patched_saleAfterOrdinaryTradeStillWorks() public {
        _deployFunded();
        ds.mint(address(0xCAFE), 1.01 ether);
        vm.startPrank(address(0xCAFE));
        amm.dumpDs(0.01 ether);
        amm.dumpDs(1 ether);
        vm.stopPrank();

        uint256 live = amm.getAmountOutDsForRa(5 ether);
        uint256 floor = _floor(100 ether, 100 ether, 5 ether);
        ra.mint(address(this), 2 ether);
        router.swapRaForDs(1 ether, 5 ether);
        emit log_named_decimal_uint("5 DS reserve-sale RA after 1.01 DS of ordinary sales", live, 18);
        assertGe(live, floor, "inside tolerance");
        assertEq(router.lastReserveSaleProfit(), live, "sale paid the live quote");

        // A second reserve-sale buy in the same block also goes through: the
        // reference moved by the first sale, not by the outside trades.
        assertEq(router.refReserveDs(), 105 ether, "reference moved by the sale only");
        uint256 live2 = amm.getAmountOutDsForRa(5 ether);
        router.swapRaForDs(1 ether, 5 ether);
        emit log_named_decimal_uint("second 5 DS reserve-sale RA", live2, 18);
        assertEq(router.lpProfitRa(), live + live2, "both sales booked");
        assertEq(router.dsReserve(), 0, "reserve sold");
    }

    /// A lasting price move larger than the tolerance: the sale reverts in the
    /// block of the move, then the reference catches up through a later router
    /// call and reserve sales resume at the new price.
    function test_patched_referenceFollowsLastingPriceMove() public {
        _deployFunded();
        uint256 b = block.number;
        ds.mint(address(0xCAFE), 30 ether);
        vm.prank(address(0xCAFE));
        amm.dumpDs(30 ether);
        ra.mint(address(this), 3 ether);

        vm.expectRevert(bytes("InsufficientOutputAmount"));
        router.swapRaForDs(1 ether, 10 ether);

        // Next block: an ordinary buy without a reserve sale observes the moved pool.
        vm.roll(b + 1);
        router.swapRaForDs(1 ether, 0);
        assertEq(router.refReserveDs(), 100 ether, "reference not yet moved");
        assertEq(router.obsReserveDs(), 130 ether, "moved pool observed");

        // A block later that observation is the reference and the sale goes through.
        vm.roll(b + 2);
        uint256 live = amm.getAmountOutDsForRa(10 ether);
        router.swapRaForDs(1 ether, 10 ether);
        emit log_named_decimal_uint("reserve-sale RA after the move", live, 18);
        // 130 DS observed in the previous block, plus the 10 DS this sale added.
        assertEq(router.refReserveDs(), 140 ether, "reference moved to the observed pool");
        assertEq(router.lastReserveSaleProfit(), live, "sale paid the live quote");
        assertEq(router.dsReserve(), 0, "reserve sold");
    }
}
