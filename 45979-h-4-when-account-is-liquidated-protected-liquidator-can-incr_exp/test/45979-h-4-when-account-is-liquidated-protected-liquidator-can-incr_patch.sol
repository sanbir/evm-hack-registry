// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Market.liquidate rejects a
// protected order that increases the position, the check Equilibria restored in
// perennial-v2 PR 554 (InvariantLib: `!newOrder.pos().eq(UFixed6Lib.ZERO)`).
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import {Exploit, Cash, Market} from "../patch/src/test/45979-h-4-when-account-is-liquidated-protected-liquidator-can-incr.sol";

// Patch verification for finding 45979 (Perennial V2 H-4, protected liquidation
// increases the position). The control (the attack succeeds on the original code) is
// the PoC's own test, test/45979-h-4-when-account-is-liquidated-protected-liquidator-can-incr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45979PatchTest is Test {
    uint256 constant HUGE = uint256(2 ** 62 - 1);

    /// Same attack, patched Market: the liquidation that would store long = 2**62-1
    /// reverts, so no huge position exists to mark and the maker cash stays put.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Market market = e.market();
        Cash cash = e.cash();
        assertEq(cash.balanceOf(address(market)), HUGE, "setup: maker cash");
        assertEq(market.magnitudeOf(address(e)), 10, "setup: position 10, fully pending close");

        vm.expectRevert(bytes("MarketInvalidProtectionError"));
        e.run();

        assertEq(cash.balanceOf(address(market)), HUGE, "maker cash stays in the market");
        assertEq(cash.balanceOf(address(e)), 0, "liquidated account received nothing");
        assertEq(e.paid(), 0, "nothing paid");
        assertEq(market.magnitudeOf(address(e)), 10, "position not increased");
        assertEq(market.price(), 1e18, "price commit rolled back with the attack");
    }

    /// An honest protected liquidation of a pending full close still goes through: it
    /// adds no position, the account ends flat, and a later price move pays it nothing.
    function test_patched_liquidationOfPendingCloseStillWorks() public {
        Cash cash = new Cash();
        Market market = new Market(cash);
        cash.mint(address(market), HUGE);
        address account = makeAddr("account");
        market.seed(account, 10, 10, 1e18, false);

        assertTrue(market.liquidate(account, 0), "liquidation accepted");
        assertEq(market.magnitudeOf(account), 0, "position closed");

        market.commitPrice(2e18);
        assertEq(market.settle(account), 0, "no pnl on a closed position");
        assertEq(cash.balanceOf(address(market)), HUGE, "maker cash intact");
        assertEq(cash.balanceOf(account), 0, "account paid nothing");
    }

    /// The other protection rules are unchanged: a maintained account or one without a
    /// pending full close is still refused (returns false), and any increase reverts,
    /// even back to the old size of 10.
    function test_patched_otherProtectionRulesUnchanged() public {
        Cash cash = new Cash();
        Market market = new Market(cash);
        address maintained = makeAddr("maintained");
        address notClosing = makeAddr("notClosing");
        address closing = makeAddr("closing");
        market.seed(maintained, 10, 10, 1e18, true);
        market.seed(notClosing, 10, 4, 1e18, false);
        market.seed(closing, 10, 10, 1e18, false);

        assertFalse(market.liquidate(maintained, 0), "maintained account not liquidated");
        assertFalse(market.liquidate(notClosing, 0), "no pending full close");
        assertEq(market.magnitudeOf(notClosing), 10, "untouched");

        vm.expectRevert(bytes("MarketInvalidProtectionError"));
        market.liquidate(closing, 10);
        assertEq(market.magnitudeOf(closing), 10, "re-open rejected");
    }
}
