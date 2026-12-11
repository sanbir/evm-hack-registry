// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VeToken.increase computes the
// new bias from the stored lock (userAmount) alone, without adding `amount` a second time,
// as the finding's recommended diff does in veRAACToken.increase. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/57208-attackers-can-double-voting-power-and-vetoken-amount-by-lock.sol";

// Patch verification for finding 57208 (veRAACToken.increase double-counts the increase).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57208-attackers-can-double-voting-power-and-vetoken-amount-by-lock_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57208PatchTest is Test {
    /// Same attack, patched VeToken: the dust lock plus increase mints 100 ve, not
    /// 200 ether - 1, so the exploit's own check that it got the doubled power reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        VeToken ve = e.ve();
        RaacToken raac = e.raac();

        vm.expectRevert(bytes("power"));
        e.run();

        // The run was rolled back: no ve, no voting power, the RAAC is still with the exploit.
        assertEq(ve.balanceOf(address(e)), 0, "no ve minted");
        assertEq(ve.getVotingPower(address(e)), 0, "no voting power");
        assertEq(raac.balanceOf(address(e)), 100 ether, "raac not locked");

        // The same two calls, made directly, now mint exactly one ve per RAAC.
        vm.startPrank(address(e));
        ve.lock(1, ve.MAX_LOCK_DURATION());
        ve.increase(100 ether - 1);
        vm.stopPrank();
        assertEq(ve.lockedAmount(address(e)), 100 ether, "locked");
        assertEq(ve.balanceOf(address(e)), 100 ether, "ve = 100, not 200 - 1 wei");
        assertEq(ve.getVotingPower(address(e)), 100 ether, "voting power = 100");
        emit log_named_decimal_uint("patched dust-lock + increase ve", ve.balanceOf(address(e)), 18);
    }

    /// Honest users: a single lock and a lock followed by increases give the same ve and
    /// voting power for the same RAAC, and every increase adds its amount exactly once.
    function test_patched_lockAndIncreaseMintOneVePerRaac() public {
        RaacToken raac = new RaacToken();
        VeToken ve = new VeToken(raac);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        raac.mint(alice, 100 ether);
        raac.mint(bob, 100 ether);

        vm.startPrank(alice);
        raac.approve(address(ve), type(uint256).max);
        ve.lock(100 ether, ve.MAX_LOCK_DURATION());
        vm.stopPrank();

        vm.startPrank(bob);
        raac.approve(address(ve), type(uint256).max);
        ve.lock(40 ether, ve.MAX_LOCK_DURATION());
        assertEq(ve.balanceOf(bob), 40 ether, "after lock");
        ve.increase(25 ether);
        assertEq(ve.balanceOf(bob), 65 ether, "after first increase");
        ve.increase(35 ether);
        vm.stopPrank();

        assertEq(ve.balanceOf(alice), 100 ether, "alice single lock");
        assertEq(ve.getVotingPower(alice), 100 ether, "alice power");
        assertEq(ve.lockedAmount(bob), 100 ether, "bob locked");
        assertEq(ve.balanceOf(bob), ve.balanceOf(alice), "same ve for the same RAAC");
        assertEq(ve.getVotingPower(bob), ve.getVotingPower(alice), "same power for the same RAAC");
        assertEq(raac.balanceOf(address(ve)), 200 ether, "locker holds both deposits");

        // increase still requires an existing lock
        address carol = makeAddr("carol");
        vm.prank(carol);
        vm.expectRevert(bytes("no lock"));
        ve.increase(1);
    }
}
