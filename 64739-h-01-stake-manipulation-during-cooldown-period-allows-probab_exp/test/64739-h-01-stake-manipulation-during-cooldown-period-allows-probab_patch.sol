// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): once the cooldown flag is
// set, Wheel.join() and Wheel.joinDuringCooldown() revert "frozen", so the stakes the
// roll is measured against cannot change any more. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    Prize,
    Wheel
} from "../patch/src/test/64739-h-01-stake-manipulation-during-cooldown-period-allows-probab.sol";

// Patch verification for finding 64739 (Souls.club Wheel, stake growth during cooldown).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64739-h-01-stake-manipulation-during-cooldown-period-allows-probab_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding64739PatchTest is Test {
    address constant VICTIM = address(0xBEEF);

    /// Same attack, patched Wheel: the extra 1,000 stake during cooldown reverts, the
    /// whole run() is rolled back and nobody is paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Wheel wheel = e.wheel();
        Prize prize = e.prize();

        vm.expectRevert(bytes("frozen"));
        e.run();

        // The revert unwinds run(): no stake, no winner, no payout.
        assertEq(e.won(), 0, "attacker won nothing");
        assertEq(prize.balanceOf(address(e)), 0, "attacker holds no PRIZE");
        assertEq(wheel.stakeA(), 0, "no attacker stake booked");
        assertEq(wheel.winner(), address(0), "no winner");

        // Replay the steps one by one: the stake stays 1 and roll 50 pays the victim.
        // The attacker seat is the Exploit contract, set when it deployed the Wheel.
        prize.mint(address(wheel), 100 ether);
        wheel.join(address(e), 1);
        wheel.join(VICTIM, 100);
        assertTrue(wheel.cooldown(), "cooldown set");

        vm.expectRevert(bytes("frozen"));
        wheel.joinDuringCooldown(1000);
        // The other entry point is frozen too: join() cannot raise a stake either.
        vm.expectRevert(bytes("frozen"));
        wheel.join(address(e), 1000);

        wheel.spin();

        assertEq(wheel.stakeA(), 1, "attacker stake frozen at 1");
        assertEq(wheel.stakeV(), 100, "victim stake unchanged");
        assertEq(wheel.winner(), VICTIM, "roll 50 selects the victim");
        assertEq(prize.balanceOf(address(e)), 0, "attacker is not paid");
        assertEq(prize.balanceOf(address(wheel)), 100 ether, "the 100 PRIZE stays in the wheel");
    }

    /// The Wheel still works: stakes placed before the round locks count in full, and a
    /// player who legitimately staked more before cooldown still wins roll 50 and is paid.
    function test_patched_stakesBeforeCooldownStillCount() public {
        Prize prize = new Prize();
        Wheel wheel = new Wheel(prize, address(this), VICTIM);
        prize.mint(address(wheel), 100 ether);

        wheel.join(address(this), 1);
        assertFalse(wheel.cooldown(), "one seat: no cooldown yet");
        wheel.join(address(this), 1000); // topping up before the round locks is allowed
        assertEq(wheel.stakeA(), 1001, "pre-cooldown top-up counted");
        wheel.join(VICTIM, 100);
        assertTrue(wheel.cooldown(), "both seats filled: cooldown set");

        wheel.spin();
        assertEq(wheel.winner(), address(this), "roll 50 < 1001 selects the attacker seat");
        assertEq(prize.balanceOf(address(this)), 100 ether, "the winner is paid 100 PRIZE");
        assertEq(prize.balanceOf(address(wheel)), 0, "wheel paid out");
    }
}
