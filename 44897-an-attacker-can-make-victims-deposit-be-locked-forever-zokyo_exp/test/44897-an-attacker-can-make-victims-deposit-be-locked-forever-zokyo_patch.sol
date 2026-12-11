// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Water.deposit credits
// msg.sender and sets userTimelock[msg.sender], ignoring `receiver`, the fix Vaultka
// shipped in its Water vault. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/44897-an-attacker-can-make-victims-deposit-be-locked-forever-zokyo.sol";

// Patch verification for finding 44897 (a deposit for the victim resets their unlock).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44897-an-attacker-can-make-victims-deposit-be-locked-forever-zokyo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44897PatchTest is Test {
    /// Same attack, patched Water: deposit(1, victim) no longer touches the victim's
    /// timelock, so run()'s check that the lock was reset fails and the run reverts.
    /// Replaying the same calls by hand shows the victim still withdraws all 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("lock reset"));
        e.run();

        // The same calls, one by one, from this contract as the attacker.
        Asset token = e.token();
        Water water = e.water();
        Depositor victim = e.victim();
        token.mint(address(water), 1000);
        water.seedMatured(address(victim), 1000);
        token.mint(address(this), 1);
        token.approve(address(water), 1);
        water.deposit(1, address(victim));

        assertEq(water.userTimelock(address(victim)), block.timestamp, "victim's unlock not moved");
        assertEq(water.assets(address(victim)), 1000, "dust not credited to the victim");
        assertEq(water.assets(address(this)), 1, "dust credited to the attacker");
        assertEq(water.userTimelock(address(this)), block.timestamp + 30 days, "attacker locks only himself");

        victim.withdraw(water, 1000);
        assertEq(token.balanceOf(address(victim)), 1000, "victim withdrew 1000");
        assertEq(water.assets(address(victim)), 0, "victim fully out");
        console2.log("victim withdrew", token.balanceOf(address(victim)));
        console2.log("victim timelock", water.userTimelock(address(victim)));
    }

    /// An honest deposit still works: the caller is credited, locked for 30 days,
    /// and withdraws after the lock.
    function test_patched_depositLocksAndWithdrawsAfterLock() public {
        Asset token = new Asset();
        Water water = new Water(token);
        address user = address(0xA11CE);
        token.mint(user, 100);

        vm.startPrank(user);
        token.approve(address(water), 100);
        water.deposit(100, user);
        assertEq(water.assets(user), 100, "credited");
        assertEq(water.userTimelock(user), block.timestamp + 30 days, "locked 30 days");

        vm.expectRevert(bytes("locked"));
        water.withdraw(100);

        vm.warp(block.timestamp + 30 days);
        water.withdraw(100);
        vm.stopPrank();
        assertEq(token.balanceOf(user), 100, "withdrawn after the lock");
        assertEq(water.assets(user), 0, "no assets left");
    }

    /// The fix does not open the lockup bypass Zokyo flagged in the first attempted fix:
    /// naming another receiver credits the caller, so the other account cannot withdraw
    /// the deposit immediately and the caller's own funds stay locked.
    function test_patched_depositForOtherCannotBypassLock() public {
        Asset token = new Asset();
        Water water = new Water(token);
        address user = address(0xA11CE);
        address other = address(0xB0B);
        token.mint(user, 100);

        vm.startPrank(user);
        token.approve(address(water), 100);
        water.deposit(100, other);
        vm.expectRevert(bytes("locked"));
        water.withdraw(100);
        vm.stopPrank();

        assertEq(water.assets(other), 0, "nothing credited to the other account");
        assertEq(water.userTimelock(other), 0, "other account untouched");
        vm.prank(other);
        vm.expectRevert(); // no assets: underflow
        water.withdraw(100);
        assertEq(token.balanceOf(address(water)), 100, "deposit stays locked in the vault");
    }
}
