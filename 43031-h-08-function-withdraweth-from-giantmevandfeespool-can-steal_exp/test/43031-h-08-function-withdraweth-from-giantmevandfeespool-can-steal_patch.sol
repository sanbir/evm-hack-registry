// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GiantMevAndFeesPool.withdrawETH
// burns lpTokenETH before decrementing idleETH, the order Stakehouse shipped in
// GiantPoolBase._withdrawETH. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/43031-h-08-function-withdraweth-from-giantmevandfeespool-can-steal.sol";

// Patch verification for finding 43031 (H-08: idleETH reduced before the LP burn).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43031-h-08-function-withdraweth-from-giantmevandfeespool-can-steal_exp.sol.
//
// Run offline: forge test --offline -vv
contract GiantPoolRewardTheftPatchTest is Test {
    /// Same attack, patched pool: the reward hook sees the pre-withdraw idleETH,
    /// so userB receives only their principal and run()'s profit check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        uint256 depositAmount = e.DEPOSIT_AMOUNT();
        vm.deal(address(e.userA()), depositAmount);
        vm.deal(address(e.userB()), depositAmount);

        GiantMevAndFeesPool pool = e.pool();
        Depositor userA = e.userA();
        Depositor userB = e.userB();

        vm.expectRevert(bytes("userB should have profited beyond their own principal"));
        e.run();

        // The run, including both deposits, was rolled back.
        assertEq(address(userA).balance, depositAmount, "userA still holds their principal");
        assertEq(address(userB).balance, depositAmount, "userB still holds their principal");
        assertEq(address(pool).balance, 0, "pool holds nothing after the revert");
        assertEq(pool.lpTokenETH().balanceOf(address(userA)), 0, "no LP minted");
        assertEq(pool.lpTokenETH().balanceOf(address(userB)), 0, "no LP minted");
    }

    /// The patched pool still serves honest users: a two-depositor withdrawal
    /// returns exactly the withdrawer's principal and leaves the other claim fully backed.
    function test_patched_withdrawReturnsOnlyPrincipal() public {
        GiantMevAndFeesPool pool = new GiantMevAndFeesPool();

        address userOne = makeAddr("feesAndMevUserOne");
        address userTwo = makeAddr("feesAndMevUserTwo");
        vm.deal(userOne, 4 ether);
        vm.deal(userTwo, 4 ether);

        vm.prank(userOne);
        pool.depositETH{value: 4 ether}(4 ether);

        vm.startPrank(userTwo);
        pool.depositETH{value: 4 ether}(4 ether);
        pool.withdrawETH(4 ether);
        vm.stopPrank();

        assertEq(userTwo.balance, 4 ether, "userTwo gets back exactly their own principal");
        assertEq(userOne.balance, 0, "userOne has not withdrawn");
        assertEq(address(pool).balance, 4 ether, "pool still fully covers userOne's claim");
        assertEq(pool.idleETH(), 4 ether, "idleETH tracks the remaining deposit");
        assertEq(pool.lpTokenETH().balanceOf(userOne), 4 ether, "userOne's LP is intact");
        assertEq(pool.lpTokenETH().balanceOf(userTwo), 0, "userTwo's LP was burned");
        assertEq(pool.totalRewardsReceived(), 0, "no phantom reward was booked");

        vm.prank(userOne);
        pool.withdrawETH(4 ether);
        assertEq(userOne.balance, 4 ether, "userOne can still withdraw their full principal");
        assertEq(address(pool).balance, 0, "pool is empty after both honest withdrawals");
        assertEq(pool.idleETH(), 0, "idleETH is zero");
    }
}
