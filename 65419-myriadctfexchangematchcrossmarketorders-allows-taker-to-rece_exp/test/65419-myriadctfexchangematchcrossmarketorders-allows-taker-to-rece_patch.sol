// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): in matchCrossMarketOrders
// the taker pays fillAmount * price / ONE like every maker (topped up only for rounding
// dust), and any surplus above fillAmount is sent to the fee module sink, the fix Myriad
// shipped in polkamarkets-js d4300b9 + c820bcf. Everything else, including the Exploit
// and the attack it runs, is the vulnerable file unchanged.
import "../patch/src/test/65419-myriadctfexchangematchcrossmarketorders-allows-taker-to-rece.sol";

// Patch verification for finding 65419 (taker gets YES for free when priceSum > ONE).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65419-myriadctfexchangematchcrossmarketorders-allows-taker-to-rece_exp.sol.
//
// Run: cd 65419-myriadctfexchangematchcrossmarketorders-allows-taker-to-rece_exp && forge test --offline -vv

/// Plays the PoC's three orders (0.60 + 0.60 + 0.10 = 1.30, fill 100) without the
/// PoC's "bug happened" requires, so the patched balances can be inspected.
contract CrossMatchDriver {
    uint256 public constant ONE = 1e18;
    MockERC20 public wcol;
    ConditionalTokens public ctf;
    MyriadCTFExchange public exchange;
    Helper public alice;
    Helper public bob;
    Helper public charlie;

    constructor() {
        wcol = new MockERC20("WCOL", "WCOL");
        ctf = new ConditionalTokens();
        exchange = new MyriadCTFExchange(wcol, ctf);
        alice = new Helper(wcol, exchange);
        bob = new Helper(wcol, exchange);
        charlie = new Helper(wcol, exchange);
        wcol.mint(address(alice), 200 ether);
        wcol.mint(address(bob), 200 ether);
        wcol.mint(address(charlie), 200 ether);
        alice.approveMax();
        bob.approveMax();
        charlie.approveMax();
    }

    function matchThree(uint256 p0, uint256 p1, uint256 p2, uint256 fill) external {
        MyriadCTFExchange.Order[] memory orders = new MyriadCTFExchange.Order[](3);
        orders[0] = MyriadCTFExchange.Order(address(alice), 1, 0, MyriadCTFExchange.Side.Buy, fill, p0);
        orders[1] = MyriadCTFExchange.Order(address(bob), 2, 0, MyriadCTFExchange.Side.Buy, fill, p1);
        orders[2] = MyriadCTFExchange.Order(address(charlie), 3, 0, MyriadCTFExchange.Side.Buy, fill, p2);
        exchange.matchCrossMarketOrders(orders, fill);
    }
}

contract MyriadFreeYesPatchTest is Test {
    uint256 constant ONE = 1e18;
    address constant ADAPTER = address(0xAdA9);
    address constant FEE_MODULE = address(0xFEE);

    /// Same attack, patched exchange: the taker now pays its 0.10 price, so the PoC's
    /// require(charliePaid == 0) fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 wcol = e.wcol();
        address charlie = address(e.charlie());

        vm.expectRevert(bytes("taker should pay zero"));
        e.run();

        // Rolled back: nobody was funded, nothing minted, nothing left on the exchange.
        assertEq(wcol.balanceOf(address(e.exchange())), 0, "exchange holds nothing");
        assertEq(e.ctf().balanceOf(e.ctf().getTokenId(3, 0), charlie), 0, "no YES minted");
        assertEq(e.charliePaid(), 0, "run did not complete");
    }

    /// The same 1.30 match completed on the patched code: every buyer pays its own price,
    /// the taker gets no free YES, and the 30 surplus reaches the fee module instead of
    /// being stuck on the exchange.
    function test_patched_takerPaysAndSurplusToFeeModule() public {
        CrossMatchDriver d = new CrossMatchDriver();
        MockERC20 wcol = d.wcol();
        d.matchThree((60 * ONE) / 100, (60 * ONE) / 100, (10 * ONE) / 100, 100 ether);

        uint256 charliePaid = 200 ether - wcol.balanceOf(address(d.charlie()));
        emit log_named_decimal_uint("taker paid", charliePaid, 18);
        emit log_named_decimal_uint("fee module got", wcol.balanceOf(FEE_MODULE), 18);
        assertEq(charliePaid, 10 ether, "taker pays 0.10 * 100");
        assertEq(200 ether - wcol.balanceOf(address(d.alice())), 60 ether, "alice pays 60");
        assertEq(200 ether - wcol.balanceOf(address(d.bob())), 60 ether, "bob pays 60");
        assertEq(d.ctf().balanceOf(d.ctf().getTokenId(3, 0), address(d.charlie())), 100 ether, "taker gets 100 YES");
        assertEq(wcol.balanceOf(ADAPTER), 100 ether, "adapter gets fillAmount");
        assertEq(wcol.balanceOf(FEE_MODULE), 30 ether, "surplus to fee module");
        assertEq(wcol.balanceOf(address(d.exchange())), 0, "nothing stuck on the exchange");
    }

    /// Honest match with priceSum == ONE where every notional rounds down
    /// (1/3 + 1/3 + 1/3 of 100e18 + 1 wei): the taker tops up the rounding dust so the
    /// adapter still gets exactly fillAmount, with no surplus and nothing stuck.
    function test_patched_exactPriceSumRoundingStillWorks() public {
        CrossMatchDriver d = new CrossMatchDriver();
        MockERC20 wcol = d.wcol();
        uint256 third = ONE / 3; // 333333333333333333
        uint256 fill = 100 ether + 1;
        // ONE/3 * 3 = ONE - 1, so give the taker one extra wei of price to make the sum ONE.
        d.matchThree(third, third, third + 1, fill);

        uint256 makerEach = fill * third / ONE;
        uint256 alicePaid = 200 ether - wcol.balanceOf(address(d.alice()));
        uint256 charliePaid = 200 ether - wcol.balanceOf(address(d.charlie()));
        assertEq(alicePaid, makerEach, "maker pays own price");
        assertEq(alicePaid + (200 ether - wcol.balanceOf(address(d.bob()))) + charliePaid, fill, "buyers fund exactly fill");
        assertGt(charliePaid, fill * (third + 1) / ONE, "taker tops up the rounding dust");
        assertEq(wcol.balanceOf(ADAPTER), fill, "adapter gets fillAmount");
        assertEq(wcol.balanceOf(FEE_MODULE), 0, "no surplus");
        assertEq(wcol.balanceOf(address(d.exchange())), 0, "nothing stuck");
        for (uint256 m = 1; m <= 3; m++) {
            Helper h = m == 1 ? d.alice() : (m == 2 ? d.bob() : d.charlie());
            assertEq(d.ctf().balanceOf(d.ctf().getTokenId(m, 0), address(h)), fill, "YES minted");
        }
    }
}
