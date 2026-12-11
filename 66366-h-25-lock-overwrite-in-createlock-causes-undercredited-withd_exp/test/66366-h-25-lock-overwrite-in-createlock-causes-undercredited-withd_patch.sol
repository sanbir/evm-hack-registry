// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VeRAACToken.createLock reverts
// with LockFound when the user already has a lock with a nonzero amount, instead of
// writing the new struct over it. Everything else is byte-for-byte the vulnerable file,
// including the Exploit (which deploys veRAAC with guardSecondLock = false) and its run.
import "../patch/src/test/66366-h-25-lock-overwrite-in-createlock-causes-undercredited-withd.sol";

// Patch verification for finding 66366 (Pashov H-25, lock overwrite in createLock).
// The control (the second lock overwrites the first on the original code) is the PoC's
// own test, test/66366-h-25-lock-overwrite-in-createlock-causes-undercredited-withd_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66366PatchTest is Test {
    uint256 internal constant AMOUNT = 1000 ether;

    /// Same attack, patched veRAAC: the second lock reverts with LockFound, the whole run is
    /// rolled back, and no RAAC is left in veRAAC without a lock record.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken raac = e.raac();
        VeRAACToken ve = e.ve();
        assertFalse(ve.guardSecondLock(), "setup: the exploit's veRAAC has the lock() guard off");

        vm.expectRevert(bytes("LockFound"));
        e.run();

        // Nothing is stuck: no debit landed, no lock and no total were recorded.
        assertEq(raac.balanceOf(address(ve)), 0, "no RAAC stuck in veRAAC");
        assertEq(ve.totalLocked(), 0, "totalLocked unchanged");
        assertEq(ve.getLockPosition(address(e)).amount, 0, "no lock recorded");
        assertEq(e.stuck(), 0, "stuck never set");

        // The same two locks by a user holding 2000 RAAC: the first is accepted, the second
        // reverts and leaves exactly one 1000 debit, which withdraw returns in full.
        raac.mint(address(this), 2 * AMOUNT);
        raac.approve(address(ve), 2 * AMOUNT);
        ve.lock(AMOUNT, 0);
        vm.expectRevert(bytes("LockFound"));
        ve.lock(AMOUNT, 0);
        assertEq(raac.balanceOf(address(ve)), AMOUNT, "one debit");
        assertEq(ve.getLockPosition(address(this)).amount, AMOUNT, "record matches the debit");
        assertEq(ve.totalLocked(), AMOUNT, "totalLocked matches the record");
        ve.withdraw();
        assertEq(raac.balanceOf(address(ve)), 0, "nothing left behind");
        assertEq(raac.balanceOf(address(this)), 2 * AMOUNT, "user made whole");
        console2.log("patched: RAAC left in veRAAC after withdraw", raac.balanceOf(address(ve)));
    }

    /// The patched veRAAC still serves honest users: lock, withdraw at maturity, lock again
    /// after the previous lock is withdrawn, and totalLocked tracks several users.
    function test_patched_lockWithdrawRelockStillWork() public {
        MockToken raac = new MockToken();
        VeRAACToken ve = new VeRAACToken(raac, false);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        raac.mint(alice, 3000 ether);
        raac.mint(bob, 500 ether);
        vm.prank(alice);
        raac.approve(address(ve), type(uint256).max);
        vm.prank(bob);
        raac.approve(address(ve), type(uint256).max);

        vm.prank(alice);
        ve.lock(1000 ether, 30 days);
        vm.prank(bob);
        ve.lock(500 ether, 0);
        assertEq(ve.totalLocked(), 1500 ether, "two users locked");
        assertEq(ve.getLockPosition(alice).end, block.timestamp + 30 days, "alice end");

        // Not mature yet.
        vm.prank(alice);
        vm.expectRevert(bytes("locked"));
        ve.withdraw();

        vm.warp(block.timestamp + 30 days);
        vm.prank(alice);
        ve.withdraw();
        assertEq(raac.balanceOf(alice), 3000 ether, "alice got her 1000 back");
        assertEq(ve.totalLocked(), 500 ether, "only bob left");

        // The record was deleted on withdraw, so a fresh lock is allowed again.
        vm.prank(alice);
        ve.lock(2000 ether, 0);
        assertEq(ve.getLockPosition(alice).amount, 2000 ether, "relock recorded");
        assertEq(ve.totalLocked(), 2500 ether, "total = alice 2000 + bob 500");
        assertEq(raac.balanceOf(address(ve)), 2500 ether, "balance matches totalLocked");

        vm.prank(bob);
        ve.withdraw();
        vm.prank(alice);
        ve.withdraw();
        assertEq(ve.totalLocked(), 0, "all withdrawn");
        assertEq(raac.balanceOf(address(ve)), 0, "veRAAC empty");
        assertEq(raac.balanceOf(alice), 3000 ether, "alice whole");
        assertEq(raac.balanceOf(bob), 500 ether, "bob whole");
    }
}
