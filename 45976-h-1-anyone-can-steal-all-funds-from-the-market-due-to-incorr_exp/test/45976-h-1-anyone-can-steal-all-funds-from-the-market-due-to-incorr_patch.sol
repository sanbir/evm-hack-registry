// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Market.validate adds the
// price gap of every intent still pending on the account to its collateral, the fix
// Perennial shipped in perennial-v2 PR 553 (InvariantLib + Market._loadUpdateContext).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/45976-h-1-anyone-can-steal-all-funds-from-the-market-due-to-incorr.sol";

// Patch verification for finding 45976 (Perennial V2 H-1, pending intent pnl ignored).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45976-h-1-anyone-can-steal-all-funds-from-the-market-due-to-incorr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45976PatchTest is Test {
    address internal constant TAKER = address(0x7A4E4);
    address internal constant LP = address(0x190);

    /// Same attack, patched Market: the third intent's health check counts the two
    /// pending -20 gaps, 40 - 40 - 20 = -20 < 0, so submit reverts with "health" and the
    /// whole run (deposit, submits, settle, withdraw) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Cash cash = e.cash();
        Market market = e.market();
        assertEq(cash.balanceOf(address(e)), 40 ether, "setup: attacker holds 40");
        assertEq(cash.balanceOf(address(market)), 60 ether, "setup: LP holds 60");

        vm.expectRevert(bytes("health"));
        e.run();

        // Nothing was withdrawn: the LP's 60 is still in the market, the attacker keeps
        // exactly its 40, and no account was pushed below zero.
        assertEq(cash.balanceOf(address(market)), 60 ether, "LP funds intact");
        assertEq(market.collateral(LP), 60 ether, "LP collateral intact");
        assertEq(cash.balanceOf(address(e)), 40 ether, "attacker gained nothing");
        assertEq(market.collateral(TAKER), 0, "taker never went negative");
        assertEq(market.collateral(address(e)), 0, "maker credited nothing");
        assertEq(e.withdrawn(), 0, "no withdrawal");
        assertEq(market.pending(), 0, "no intent left pending");
    }

    /// The patched Market still accepts intents while the summed health stays >= 0,
    /// settles them, and pays the maker exactly what the taker lost.
    function test_patched_intentsWithinCollateralStillSettle() public {
        Cash cash = new Cash();
        Market market = new Market(cash);
        address maker = address(0xA11CE);
        cash.mint(address(this), 100 ether);
        cash.approve(address(market), type(uint256).max);
        market.deposit(LP, 60 ether);
        market.deposit(TAKER, 40 ether);

        // A single intent sees the plain 40 - 20.
        assertEq(market.validate(TAKER, 1 ether, 120 ether), 20 ether, "first gap");
        market.submit(TAKER, maker, 1 ether, 120 ether);
        // The second intent now sees the first one: 40 - 20 - 20 = 0, still allowed.
        assertEq(market.validate(TAKER, 1 ether, 120 ether), 0, "second gap counts the first");
        market.submit(TAKER, maker, 1 ether, 120 ether);
        // A third would take the taker to -20.
        vm.expectRevert(bytes("health"));
        market.submit(TAKER, maker, 1 ether, 120 ether);
        // An intent priced below the oracle improves health and is accepted.
        assertEq(market.validate(TAKER, 1 ether, 90 ether), 10 ether, "favourable intent");
        market.submit(TAKER, maker, 1 ether, 90 ether);
        assertEq(market.pending(), 3, "three intents pending");

        market.settle();
        assertEq(market.collateral(TAKER), 10 ether, "taker 40 - 20 - 20 + 10");
        assertEq(market.collateral(maker), 30 ether, "maker 20 + 20 - 10");
        assertEq(market.withdraw(maker), 30 ether, "maker paid its pnl");
        assertEq(market.withdraw(TAKER), 10 ether, "taker paid its remainder");
        assertEq(cash.balanceOf(address(market)), 60 ether, "LP's 60 untouched");
        assertEq(market.collateral(LP), 60 ether, "LP collateral untouched");
    }
}
