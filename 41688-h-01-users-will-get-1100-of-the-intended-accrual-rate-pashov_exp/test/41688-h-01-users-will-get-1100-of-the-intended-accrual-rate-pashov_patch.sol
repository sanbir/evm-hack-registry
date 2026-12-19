// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DyadXPv2._computeXP
// multiplies the base accrual modifier by 1e9, the scale Pashov H-01 recommends.
// Everything else is the vulnerable file, including Exploit.run and DyadXPv2Fixed.
import {Exploit, XpToken, DyadXPv2} from
    "../patch/src/test/41688-h-01-users-will-get-1100-of-the-intended-accrual-rate-pashov.sol";

// Patch verification for finding 41688 (DyadXPv2 base accrual uses 1e7).
// The control (the short credit on the original code) is the PoC's own test,
// test/41688-h-01-users-will-get-1100-of-the-intended-accrual-rate-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41688PatchTest is Test {
    uint256 internal constant ONE = 1_000_000_000 ether;
    uint256 internal constant SHORT = 10_000_000 ether;

    /// Same run, patched book: accrue returns the documented 1e9-scale credit, so the
    /// exploit's check for the short 1e7-scale credit reverts and nothing is minted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        XpToken xp = e.xp();
        DyadXPv2 book = e.book();

        vm.expectRevert(bytes("credited"));
        e.run();

        // The run was rolled back. The note is still the seeded deposit, with no XP.
        assertEq(e.paid(), 0, "no credit recorded");
        assertEq(xp.balanceOf(address(e)), 0, "no xp minted");
        assertEq(xp.totalSupply(), 0, "supply unchanged");
        (uint40 lastAction, uint96 deposited, uint256 lastXP, uint256 totalXP, uint256 dyadMinted) = book.notes(1);
        assertEq(lastAction, 0, "lastAction");
        assertEq(deposited, 1 ether, "deposit still seeded");
        assertEq(lastXP, 0, "lastXP");
        assertEq(totalXP, 0, "totalXP");
        assertEq(dyadMinted, 0, "dyadMinted");

        // The same note, accrued directly, is paid the documented amount.
        uint256 paid = book.accrue(1);
        assertEq(paid, ONE, "documented accrual");
        assertTrue(paid != SHORT, "not the short credit");
        assertEq(paid, SHORT * 100, "one hundred times the short credit");
        assertEq(xp.balanceOf(address(e)), ONE, "fair balance");
        console2.log("patched direct accrue");
        console2.log(paid);
    }

    /// An honest note holder is paid the documented base rate, and the credit scales
    /// with the deposit and the elapsed window.
    function test_patched_baseAccrualPaysDocumentedRate() public {
        XpToken xp = new XpToken();
        DyadXPv2 book = new DyadXPv2(xp);

        book.seed(1, address(this), 1 ether);
        uint256 one = book.accrue(1);
        assertEq(one, ONE, "1 kerosene, 1 second");
        assertEq(xp.balanceOf(address(this)), ONE, "note 1 balance");
        assertTrue(one != SHORT, "not the short credit");

        // lastAction on note 2 is 0. warp to timestamp 3 so the window is 3 seconds.
        book.seed(2, address(this), 2 ether);
        vm.warp(3);
        uint256 two = book.accrue(2);
        assertEq(two, 6_000_000_000 ether, "2 kerosene, 3 seconds");
        assertEq(xp.balanceOf(address(this)), 7_000_000_000 ether, "both notes");

        (uint40 lastAction, uint96 deposited, uint256 lastXP,,) = book.notes(1);
        assertEq(lastAction, 1, "note 1 window closed at timestamp 1");
        assertEq(deposited, 1 ether, "note 1 deposit");
        assertEq(lastXP, ONE, "note 1 keeps the documented credit");

        console2.log("documented 1 kerosene 1s");
        console2.log(one);
        console2.log("documented 2 kerosene 3s");
        console2.log(two);
    }
}
