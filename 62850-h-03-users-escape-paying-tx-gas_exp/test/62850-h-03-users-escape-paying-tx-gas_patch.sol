// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GasTank.withdraw only lets a
// user take the part of the balance not reserved by unpaid sponsored gas, the fix Etherspot
// shipped (reservedForRepayment in GasTankPaymaster.gasTankWithdraw). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/62850-h-03-users-escape-paying-tx-gas.sol";

// Patch verification for finding 62850 (Etherspot GasTankPaymaster, Shieldify H-03).
// The control (the user escapes the gas debt on the original code) is the PoC's own test,
// test/62850-h-03-users-escape-paying-tx-gas_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62850PatchTest is Test {
    /// Same run, patched GasTank: after postOp records 80 units of unpaid gas, withdraw(100)
    /// reverts, so the user's 100 units stay in the tank to cover the repayment.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        GasTank tank = exploit.gasTank();

        vm.expectRevert(bytes("insufficient"));
        exploit.run();

        // The whole run was rolled back: nothing escaped, the tank was never emptied.
        assertEq(exploit.escaped(), 0, "nothing escaped");
        assertEq(exploit.outstanding(), 0, "run rolled back");

        // The same state the exploit builds, step by step: the balance cannot drop below
        // the unpaid gas, so the 80 units owed remain collectable.
        vm.startPrank(address(exploit));
        tank.deposit(address(exploit), 100);
        tank.postOp(address(exploit), 80);
        vm.expectRevert(bytes("insufficient"));
        tank.withdraw(100);
        vm.stopPrank();
        assertEq(tank.balances(address(exploit)), 100, "balance kept");
        assertEq(tank.unpaid(address(exploit)), 80, "debt recorded");
        assertGe(tank.balances(address(exploit)), tank.unpaid(address(exploit)), "debt is covered");
        console2.log("patched: balance after blocked withdraw", tank.balances(address(exploit)));
    }

    /// Honest users still withdraw: everything when nothing is owed, and the unreserved
    /// remainder (balance - unpaid) when a sponsored operation is pending.
    function test_patched_withdrawUnreservedBalance() public {
        GasTank tank = new GasTank();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        // No sponsored gas pending: the full balance can be withdrawn, as before.
        tank.deposit(alice, 100);
        vm.prank(alice);
        tank.withdraw(100);
        assertEq(tank.balances(alice), 0, "alice withdrew everything");

        // 80 units pending: 20 are free, the 80 stay reserved for repayment.
        tank.deposit(bob, 100);
        tank.postOp(bob, 80);
        vm.prank(bob);
        tank.withdraw(20);
        assertEq(tank.balances(bob), 80, "bob keeps exactly the reserved 80");
        vm.prank(bob);
        vm.expectRevert(bytes("insufficient"));
        tank.withdraw(1);

        // A top-up above the debt is withdrawable again.
        tank.deposit(bob, 50);
        vm.prank(bob);
        tank.withdraw(50);
        assertEq(tank.balances(bob), 80, "reserved amount untouched");

        // Debt larger than the balance: nothing is withdrawable (no underflow).
        address carol = address(0xCA201);
        tank.deposit(carol, 10);
        tank.postOp(carol, 30);
        vm.prank(carol);
        vm.expectRevert(bytes("insufficient"));
        tank.withdraw(1);
        assertEq(tank.balances(carol), 10, "carol's 10 stay in the tank");
    }
}
