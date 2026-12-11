// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LockManager.createLock
// requires that the user has no existing (unwithdrawn) lock before it writes
// locks[user]. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/57158-users-can-overwrite-existing-locks-in-veraactoken-resulting.sol";

// Patch verification for finding 57158 (a second veRAACToken.lock() overwrites the
// first lock and strands its RAAC). The control (the overwrite strands 500 RAAC on the
// original code) is the PoC's own test,
// test/57158-users-can-overwrite-existing-locks-in-veraactoken-resulting_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57158PatchTest is Test {
    /// Same run, patched LockManager: the second lock(200) reverts with "lock exists",
    /// the whole run is rolled back, and no RAAC is stranded in veRAACToken.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RaacToken token = e.token();
        LockManager manager = e.manager();
        VeRAACToken ve = e.ve();

        vm.expectRevert(bytes("lock exists"));
        e.run();

        // Rolled back: the locker keeps all 1000 RAAC, veRAACToken holds nothing.
        assertEq(token.balanceOf(address(ve)), 0, "nothing stranded");
        assertEq(token.balanceOf(address(e)), 1000 ether, "locker keeps 1000");
        assertEq(manager.totalLocked(), 0, "no orphaned total");
        (uint256 amount,, bool exists) = manager.locks(address(e));
        assertEq(amount, 0, "no record");
        assertFalse(exists, "no lock");

        // Step by step outside the exploit: the first lock stands, the second is refused
        // without pulling any RAAC, and withdraw returns the full 500.
        vm.startPrank(address(e));
        ve.lock(500 ether, 0);
        vm.expectRevert(bytes("lock exists"));
        ve.lock(200 ether, 0);
        (uint256 recorded,,) = manager.locks(address(e));
        assertEq(recorded, 500 ether, "first lock intact");
        assertEq(token.balanceOf(address(ve)), 500 ether, "only the first 500 pulled");
        ve.withdraw();
        vm.stopPrank();
        assertEq(token.balanceOf(address(e)), 1000 ether, "all 500 returned");
        assertEq(token.balanceOf(address(ve)), 0, "ve empty");
        assertEq(manager.totalLocked(), 0, "total back to 0");
        console2.log("patched: stranded RAAC in veRAACToken");
        console2.log(token.balanceOf(address(ve)));
    }

    /// Honest flows still work: lock then increase() adds to the position and withdraw
    /// pays 700; after a withdraw the user can lock again.
    function test_patched_increaseAndRelockStillWork() public {
        RaacToken token = new RaacToken();
        LockManager manager = new LockManager();
        VeRAACToken ve = new VeRAACToken(token, manager);
        token.mint(address(this), 1000 ether);
        token.approve(address(ve), type(uint256).max);

        ve.lock(500 ether, 0);
        ve.increase(200 ether);
        (uint256 recorded,,) = manager.locks(address(this));
        assertEq(recorded, 700 ether, "increase keeps both");
        assertEq(manager.totalLocked(), 700 ether, "total 700");
        ve.withdraw();
        assertEq(token.balanceOf(address(this)), 1000 ether, "full 700 withdrawn");
        assertEq(token.balanceOf(address(ve)), 0, "ve empty");
        assertEq(manager.totalLocked(), 0, "nothing orphaned");

        // The record is cleared by withdraw, so a fresh lock is accepted.
        ve.lock(200 ether, 7 days);
        (uint256 amount, uint256 end, bool exists) = manager.locks(address(this));
        assertEq(amount, 200 ether, "new lock amount");
        assertEq(end, block.timestamp + 7 days, "new lock end");
        assertTrue(exists, "new lock exists");
        assertEq(manager.totalLocked(), 200 ether, "total 200");

        // A different user is not affected by this user's lock.
        address bob = address(0xB0B);
        token.mint(bob, 300 ether);
        vm.startPrank(bob);
        token.approve(address(ve), type(uint256).max);
        ve.lock(300 ether, 0);
        ve.withdraw();
        vm.stopPrank();
        assertEq(token.balanceOf(bob), 300 ether, "bob round trip");
        assertEq(manager.totalLocked(), 200 ether, "first user's lock untouched");
    }
}
