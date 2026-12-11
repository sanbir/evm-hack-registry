// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Market.getAutoDeleverageFactor
// returns (1 - x)^z instead of x^z, as the CodeHawks report recommends. Everything else is
// byte-for-byte the vulnerable file (apart from two comments), including the Exploit and its run.
import "../patch/src/test/49978-incorrect-autodeleveragefactor-codehawks-zaros-part-2-git.sol";

// Patch verification for finding 49978 (Zaros ADL factor is 0 at the start threshold).
// The control (the trader is paid 0 on the original code) is the PoC's own test,
// test/49978-incorrect-autodeleveragefactor-codehawks-zaros-part-2-git_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49978PatchTest is Test {
    address internal constant TRADER = 0x0000000000000000000000000000000000000B0b;
    uint256 internal constant DEBT_SLOT = 5; // Market.debt (forge inspect Market storage-layout)

    /// Same run, patched market: the factor at the ADL start threshold is 1, so the run's
    /// check that the stored factor is 0 fails and nothing is withheld from the trader.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usd usd = e.usd();
        Market market = e.market();

        vm.expectRevert(bytes("factor"));
        e.run();

        // Rolled back: the market holds no withheld profit and the 100 USD is still unsettled.
        assertEq(usd.balanceOf(address(market)), 0, "market keeps nothing");
        assertEq(usd.balanceOf(TRADER), 0, "nothing moved");
        assertEq(usd.balanceOf(address(e)), 100 ether, "pnl still with the settler");
        assertEq(market.kept(), 0, "kept 0");

        // The same settlement (ratio 0.5 = start threshold, 100 USD profit) on a patched
        // market pays the trader the full 100 USD and the market keeps nothing.
        Usd usd2 = new Usd();
        Market m = new Market(usd2);
        usd2.mint(address(this), 100 ether);
        usd2.approve(address(m), 100 ether);
        uint256 paid = m.settle(TRADER);

        assertEq(m.lastFactor(), 1e18, "factor 1 at the start threshold");
        assertEq(paid, 100 ether, "full pnl paid");
        assertEq(usd2.balanceOf(TRADER), 100 ether, "trader got 100");
        assertEq(m.kept(), 0, "market kept 0");
        assertEq(usd2.balanceOf(address(m)), 0, "market empty");
        console2.log("patched payout at the ADL start threshold");
        console2.log(paid);
    }

    /// The patched factor falls from 1 at the start threshold to 0 at the end threshold
    /// (linear for z = 1), stays 0 beyond the end, and is 1 when the market is not in ADL.
    function test_patched_factorFallsAcrossAdlRange() public {
        Market m = new Market(new Usd());
        UD60x18 credit = UD60x18.wrap(1000 ether);

        assertEq(_factor(m, credit, 500 ether), 1e18, "ratio 0.50 (start): 1");
        assertEq(_factor(m, credit, 650 ether), 0.5e18, "ratio 0.65 (midway): 0.5");
        assertEq(_factor(m, credit, 740 ether), 0.2e18, "ratio 0.74: 0.2");
        assertEq(_factor(m, credit, 800 ether), 0, "ratio 0.80 (end): 0");
        assertEq(_factor(m, credit, 900 ether), 0, "ratio 0.90 (past end): 0");
        assertEq(_factor(m, credit, 1000 ether), 1e18, "debt >= credit: early return 1");
    }

    /// Settlement midway through the ADL range pays half the profit and keeps the other half.
    function test_patched_settleMidwayPaysHalf() public {
        Usd usd = new Usd();
        Market m = new Market(usd);
        vm.store(address(m), bytes32(DEBT_SLOT), bytes32(uint256(650 ether)));
        assertEq(m.debt(), 650 ether, "debt slot");
        assertTrue(m.isAutoDeleverageTriggered(UD60x18.wrap(1000 ether), SD59x18.wrap(650 ether)), "adl on");

        usd.mint(address(this), 100 ether);
        usd.approve(address(m), 100 ether);
        uint256 paid = m.settle(TRADER);

        assertEq(m.lastFactor(), 0.5e18, "factor 0.5");
        assertEq(paid, 50 ether, "half paid");
        assertEq(usd.balanceOf(TRADER), 50 ether, "trader got 50");
        assertEq(m.kept(), 50 ether, "market kept 50");
        assertEq(usd.balanceOf(address(m)), 50 ether, "market holds 50");
    }

    function _factor(Market m, UD60x18 credit, int256 debt) internal view returns (uint256) {
        return UD60x18.unwrap(m.getAutoDeleverageFactor(credit, SD59x18.wrap(debt)));
    }
}
