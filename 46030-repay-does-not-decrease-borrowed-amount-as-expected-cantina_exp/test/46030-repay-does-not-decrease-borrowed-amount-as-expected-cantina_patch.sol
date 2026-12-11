// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Eggs.repay writes
// loans[msg.sender].borrowed = borrowed - amount (the newBorrow it computes), the
// assignment Eggs Finance shipped at 2f02fb77 (Cantina, February 2025). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/46030-repay-does-not-decrease-borrowed-amount-as-expected-cantina.sol";

// Patch verification for finding 46030 (repay does not decrease the borrowed amount).
// The control (the debt stays 100 on the original code) is the PoC's own test,
// test/46030-repay-does-not-decrease-borrowed-amount-as-expected-cantina_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46030PatchTest is Test {
    /// Same run, patched Eggs: the 40 SONIC payment reduces the debt to 60, so the
    /// exploit's check that the debt is still 100 fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Eggs eggs = e.eggs();
        Sonic sonic = e.sonic();

        vm.expectRevert(bytes("debt unchanged"));
        e.run();

        // Rolled back: no loan, no payment taken, nothing discarded.
        assertEq(eggs.loans(address(e)), 0, "no loan left behind");
        assertEq(sonic.balanceOf(address(eggs)), 0, "no SONIC taken");
        assertEq(sonic.balanceOf(address(e)), 0, "borrower holds nothing");
        assertEq(eggs.discarded(), 0, "nothing discarded");

        // The same steps outside the exploit's checks: the payment now counts.
        vm.startPrank(address(e));
        sonic.mint(address(eggs), 100 ether);
        eggs.borrow(100 ether);
        sonic.approve(address(eggs), 40 ether);
        eggs.repay(40 ether);
        vm.stopPrank();
        assertEq(eggs.loans(address(e)), 60 ether, "debt cut to 60");
        assertEq(sonic.balanceOf(address(eggs)), 40 ether, "Eggs holds the 40 paid");
        assertEq(sonic.balanceOf(address(e)), 60 ether, "borrower has 60 left");
        console2.log("patched debt after repaying 40 of 100:", eggs.loans(address(e)) / 1 ether);
    }

    /// An honest borrower can pay a loan down in parts and to zero; each payment is
    /// recorded once and an over-payment reverts.
    function test_patched_repayReducesDebtInSteps() public {
        Sonic sonic = new Sonic();
        Eggs eggs = new Eggs(sonic);
        sonic.mint(address(eggs), 100 ether);
        eggs.borrow(100 ether);
        sonic.approve(address(eggs), type(uint256).max);

        eggs.repay(40 ether);
        assertEq(eggs.loans(address(this)), 60 ether, "100 - 40");
        eggs.repay(25 ether);
        assertEq(eggs.loans(address(this)), 35 ether, "60 - 25");

        vm.expectRevert(); // 35 - 36 underflows: cannot repay more than owed
        eggs.repay(36 ether);
        assertEq(eggs.loans(address(this)), 35 ether, "unchanged after failed repay");

        eggs.repay(35 ether);
        assertEq(eggs.loans(address(this)), 0, "fully repaid");
        assertEq(sonic.balanceOf(address(eggs)), 100 ether, "Eggs got the 100 back");
        assertEq(sonic.balanceOf(address(this)), 0, "borrower paid everything");
    }
}
