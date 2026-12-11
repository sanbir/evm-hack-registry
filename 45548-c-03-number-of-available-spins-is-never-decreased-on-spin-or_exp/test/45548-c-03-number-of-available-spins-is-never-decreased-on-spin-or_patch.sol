// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): WheelOfGuantune.spin() decrements
// extraSpins[msg.sender] before paying the prize. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import {Exploit, Token, WheelOfGuantune} from
    "../patch/src/test/45548-c-03-number-of-available-spins-is-never-decreased-on-spin-or.sol";

// Patch verification for finding 45548 (Guanciale Stake C-03, spins never decreased).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45548-c-03-number-of-available-spins-is-never-decreased-on-spin-or_exp.sol
// (test_exploit_one_spin_drains_prize_pool).
//
// Run: forge test --offline -vv
contract Finding45548PatchTest is Test {
    /// Same attack, patched wheel: the first spin consumes the only allocation, so the exploit's
    /// own "allocation unchanged" check reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token prize = e.prize();
        WheelOfGuantune wheel = e.wheel();
        assertEq(prize.balanceOf(address(wheel)), 50 ether, "setup: wheel funded");

        vm.expectRevert(bytes("not decreased"));
        e.run();

        assertEq(prize.balanceOf(address(wheel)), 50 ether, "wheel keeps all 50 PRIZE");
        assertEq(prize.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.taken(), 0, "nothing recorded as taken");

        // The individual step the attack relies on also fails: after one paid spin, a second
        // spin on the same single allocation reverts.
        vm.startPrank(address(e));
        wheel.giveExtraSpins(address(e), 1);
        wheel.spin();
        assertEq(wheel.getAvailableSpinsOf(address(e)), 0, "allocation consumed");
        vm.expectRevert(bytes("no spins"));
        wheel.spin();
        vm.stopPrank();
        assertEq(prize.balanceOf(address(e)), 10 ether, "exactly one prize for one spin");
        assertEq(prize.balanceOf(address(wheel)), 40 ether, "rest of the pool stays");
    }

    /// An honest user with several spins can use each of them, and gets one prize per spin.
    function test_patched_eachAllocatedSpinPaysOnce() public {
        Token prize = new Token();
        WheelOfGuantune wheel = new WheelOfGuantune(prize);
        prize.mint(address(wheel), 50 ether);
        address user = makeAddr("user");
        wheel.giveExtraSpins(user, 3);

        vm.startPrank(user);
        assertEq(wheel.spin(), 3, "first spin sees 3 available");
        assertEq(wheel.getAvailableSpinsOf(user), 2, "two left");
        assertEq(wheel.spin(), 2, "second spin sees 2 available");
        assertEq(wheel.spin(), 1, "third spin sees 1 available");
        assertEq(wheel.getAvailableSpinsOf(user), 0, "none left");
        vm.expectRevert(bytes("no spins"));
        wheel.spin();
        vm.stopPrank();

        assertEq(prize.balanceOf(user), 30 ether, "three prizes");
        assertEq(prize.balanceOf(address(wheel)), 20 ether, "rest stays in the wheel");

        // A new grant is spendable again.
        wheel.giveExtraSpins(user, 1);
        vm.prank(user);
        wheel.spin();
        assertEq(prize.balanceOf(user), 40 ether, "fourth prize after a new grant");
        assertEq(wheel.getAvailableSpinsOf(user), 0, "grant consumed");
    }
}
