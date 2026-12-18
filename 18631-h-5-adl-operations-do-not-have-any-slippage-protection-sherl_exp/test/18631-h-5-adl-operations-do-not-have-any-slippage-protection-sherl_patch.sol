// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AdlUtils.executeAdl applies the
// audit's MAX_POSITION_IMPACT_FACTOR_FOR_ADL. An ADL'd position pays price impact only up to
// the cap (already in the capped execution price); the excess, priceImpactDiff, is no longer
// taken out of its pnl. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/18631-h-5-adl-operations-do-not-have-any-slippage-protection-sherl.sol";

// Patch verification for finding 18631 (GMX ADL orders have no slippage protection).
// The control (the ADL pays 4000 USDC against a 10000 USDC minimum on the original code) is
// the PoC's own test, test/18631-h-5-adl-operations-do-not-have-any-slippage-protection-sherl_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18631PatchTest is Test {
    address internal constant TRADER = 0x2222222222222222222222222222222222222222;

    function _deploy() internal returns (Usdc token, AdlUtils market) {
        token = new Usdc();
        market = new AdlUtils(token);
        token.setMinter(address(market));
    }

    /// Same run, patched ADL: the trader is paid the full 10000 USDC, so the exploit's check
    /// that it received the short 4000 fails and the whole run is rolled back. Replaying the
    /// same ADL on the patched market pays the stated minimum and the pool keeps nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AdlUtils market = e.market();
        Usdc token = e.token();

        vm.expectRevert(bytes("received"));
        e.run();

        // Rolled back: no position, no payout, nothing retained.
        assertEq(token.balanceOf(TRADER), 0, "no fill recorded");
        assertEq(token.balanceOf(address(market)), 0, "pool empty");
        (uint256 size,,) = market.positions(TRADER);
        assertEq(size, 0, "no position");

        // The same ADL steps on the patched market: open, order with acceptablePrice 0 and
        // minOutputAmount 0 (unchanged), execute.
        market.openLong(TRADER);
        uint256 minimum = market.statedMinimum();
        market.createAdlOrder(TRADER, market.SIZE_USD(), 1);
        uint256 paid = market.executeAdl(TRADER);

        console2.log("stated minimum", minimum);
        console2.log("patched payout", paid);
        console2.log("pool retained", token.balanceOf(address(market)));

        assertEq(market.storedAcceptablePrice(), 0, "order still has no price limit");
        assertEq(market.storedMinOutput(), 0, "order still has no min output");
        assertEq(market.priceImpactDiff(), 0, "no excess impact charged");
        assertEq(paid, 10_000 ether, "paid collateral + capped pnl");
        assertGe(paid, minimum, "not below the stated minimum");
        assertEq(token.balanceOf(TRADER), 10_000 ether, "trader received 10000");
        assertEq(token.balanceOf(address(market)), 0, "pool keeps no 6000 gap");
        assertTrue(market.poolPnlFactorFell(), "ADL still completes");
    }

    /// The patched ADL still works as an ADL: the position is closed in one transaction,
    /// the capped impact (1000 USDC, price 1800 instead of the 2000 oracle) is still
    /// charged, and an order that does carry a payout floor fills instead of being refused.
    function test_patched_adlClosesAtCappedImpact() public {
        (Usdc token, AdlUtils market) = _deploy();
        market.openLong(TRADER);
        market.createAdlOrder(TRADER, market.SIZE_USD(), 1);
        uint256 paid = market.executeAdl(TRADER);

        assertEq(market.cappedPrice(), 1_800 ether, "capped impact still in the price");
        assertEq(market.pnlAtCap(), 8_000 ether, "pnl at the capped price");
        assertLt(paid, market.COLLATERAL() + market.pnlAt(market.ORACLE_PRICE()), "impact up to the cap is charged");
        assertEq(paid, 10_000 ether, "collateral + capped pnl");
        (uint256 size, uint256 collateral,) = market.positions(TRADER);
        assertEq(size, 0, "position closed");
        assertEq(collateral, 0, "collateral released");
        assertTrue(market.poolPnlFactorFell(), "pool pnl factor fell");
        vm.expectRevert(bytes("position"));
        market.executeAdl(TRADER);

        // An order with a floor at the capped payout now fills instead of returning 0.
        (Usdc token2, AdlUtils market2) = _deploy();
        market2.openLong(TRADER);
        market2.createAdlOrderAtMinimum(TRADER, market2.statedMinimum());
        uint256 paid2 = market2.executeAdl(TRADER);
        assertFalse(market2.controlBlocked(), "floored order not refused");
        assertEq(paid2, 10_000 ether, "floored order pays the minimum");
        assertEq(token2.balanceOf(TRADER), 10_000 ether, "trader paid");
        assertEq(token.balanceOf(address(market)), 0, "first pool empty");
    }
}
