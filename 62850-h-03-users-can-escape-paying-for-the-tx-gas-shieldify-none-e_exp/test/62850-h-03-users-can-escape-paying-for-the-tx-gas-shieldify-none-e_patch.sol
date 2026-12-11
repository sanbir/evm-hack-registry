// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GasTank.gasTankWithdraw()
// only releases the balance that is not reserved for unpaid sponsored gas, the fix
// Etherspot shipped in commit c82e4a1 ("Audit Fixes", reservedForRepayment). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {ERC20, GasTank, Exploit} from "../patch/src/test/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e.sol";

// Patch verification for finding 62850 (Shieldify H-03, users can escape paying for the tx gas).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62850PatchTest is Test {
    address constant FEE_RECEIVER = address(0xFE);

    /// Same attack, patched tank: the withdraw after the 1,000 GAS sponsorship reverts,
    /// so the deposit stays in the tank and the user's wallet stays empty.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 token = e.token();
        GasTank tank = e.tank();

        vm.expectRevert(bytes("GasTankPaymaster_InsufficientBalance"));
        e.run();

        assertEq(token.balanceOf(address(e)), 0, "user wallet still empty");
        assertEq(token.balanceOf(address(tank)), 1000 ether, "tank keeps the 1000 GAS");
        assertEq(tank.balances(address(e)), 1000 ether, "deposit still on the books");
        assertEq(tank.balances(FEE_RECEIVER), 0, "nothing moved to the fee receiver");
    }

    /// The attack's steps one by one on the patched tank: the sponsorship is recorded,
    /// the full withdraw reverts, and the owner (the Exploit deployed the tank) can then
    /// collect the 1,000 GAS for the fee receiver.
    function test_patched_sponsoredGasIsRepaid() public {
        Exploit e = new Exploit();
        ERC20 token = e.token();
        GasTank tank = e.tank();

        vm.startPrank(address(e));
        tank.postOp(address(e), 1000 ether);
        vm.expectRevert(bytes("GasTankPaymaster_InsufficientBalance"));
        tank.gasTankWithdraw(1000 ether);
        vm.expectRevert(bytes("GasTankPaymaster_InsufficientBalance"));
        tank.gasTankWithdraw(1);
        tank.repaySponsoredTransaction(address(e), 1000 ether);
        vm.stopPrank();

        assertEq(tank.balances(FEE_RECEIVER), 1000 ether, "fee receiver credited 1000");
        assertEq(tank.sponsored(address(e)), 0, "debt cleared");
        assertEq(tank.balances(address(e)), 0, "user balance used for the repay");
        assertEq(token.balanceOf(address(e)), 0, "user could not pull the tokens back");
    }

    /// Honest users can still withdraw: everything when there is no debt, and the
    /// unreserved part while a sponsorship is unpaid; after the repay the rest is free.
    function test_patched_withdrawUnreservedBalance() public {
        ERC20 token = new ERC20();
        GasTank tank = new GasTank(token, FEE_RECEIVER);
        address user = address(0xBEEF);
        token.mint(user, 1000 ether);

        vm.startPrank(user);
        token.approve(address(tank), type(uint256).max);
        tank.deposit(1000 ether);
        tank.gasTankWithdraw(400 ether); // no debt: any amount up to the balance
        vm.stopPrank();
        assertEq(token.balanceOf(user), 400 ether, "free withdraw");
        assertEq(tank.balances(user), 600 ether, "balance after free withdraw");

        tank.postOp(user, 250 ether); // 250 GAS of sponsored gas is now owed

        vm.startPrank(user);
        vm.expectRevert(bytes("GasTankPaymaster_InsufficientBalance"));
        tank.gasTankWithdraw(351 ether); // would dip into the 250 reserved
        tank.gasTankWithdraw(350 ether); // the unreserved part is still withdrawable
        vm.stopPrank();
        assertEq(token.balanceOf(user), 750 ether, "unreserved part withdrawn");
        assertEq(tank.balances(user), 250 ether, "reserve left for the repay");

        tank.repaySponsoredTransaction(user, 250 ether); // this test contract is the owner
        assertEq(tank.balances(FEE_RECEIVER), 250 ether, "fee receiver paid");
        assertEq(tank.sponsored(user), 0, "debt cleared");

        vm.startPrank(user);
        tank.deposit(100 ether);
        tank.gasTankWithdraw(100 ether); // no debt again: full balance withdrawable
        vm.stopPrank();
        assertEq(token.balanceOf(user), 750 ether, "deposit and withdraw round-trip");
        assertEq(tank.balances(user), 0, "empty tank");
    }
}
