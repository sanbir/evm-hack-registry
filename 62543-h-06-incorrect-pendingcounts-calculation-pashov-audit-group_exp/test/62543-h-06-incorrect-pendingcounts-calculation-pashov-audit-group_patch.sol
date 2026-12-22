// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SpinLottery's
// calculatePendingPrizesForRarity() reserves exactly one prize per spin and ignores
// the caller's _prizeCount. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/62543-h-06-incorrect-pendingcounts-calculation-pashov-audit-group.sol";

// Patch verification for finding 62543 (Pashov RipIt H-06, incorrect pendingCounts).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62543-h-06-incorrect-pendingcounts-calculation-pashov-audit-group_exp.sol.
//
// Run offline: forge test --offline -vv
contract IncorrectPendingCountsPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched SpinLottery: the attacker's large-_prizeCount spin reserves
    /// one prize, not the whole pool, so the Exploit's own check that it reserved
    /// everything fails and run() reverts. Nothing is locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("attacker did not reserve whole pool"));
        e.run();

        // The whole run is rolled back: no over-reservation recorded anywhere.
        assertEq(e.attackerReserved(), 0, "no reservation recorded");
        assertEq(e.overReservation(), 0, "no over-reservation");
        assertFalse(e.victimReverted(), "victim never DoSed");
        assertEq(e.markerAddr(), address(0), "no harm marker minted");
    }

    /// The same two spins, step by step on the patched contract: the attacker's
    /// spin(_, 3) reserves 1 of the 3 prizes and the victim's spin(_, 1) succeeds.
    function test_patched_victimSpinAfterLargePrizeCountSpin() public {
        SpinLottery lottery = new SpinLottery();
        lottery.configure(1, 100, 3, 100);

        lottery.spin(10, 3); // attacker: same _prizeCount as the Exploit
        assertEq(lottery.pendingReserved(1), 1, "large _prizeCount reserves one prize");

        lottery.spin(10, 1); // victim: no InsufficientPrizes
        assertEq(lottery.pendingReserved(1), 2, "victim's spin reserved its own prize");
        assertEq(lottery.getAvailablePrizes(1), 3, "prizes still in the pool");
    }

    /// Honest use is unchanged: every spin reserves one prize until the pool's 3 prizes
    /// are all reserved, and only then does a further spin revert InsufficientPrizes.
    function test_patched_spinsReserveOneEachUntilPoolFull() public {
        SpinLottery lottery = new SpinLottery();
        lottery.configure(1, 100, 3, 100);

        lottery.spin(10, 1);
        lottery.spin(10, 5);
        lottery.spin(10, 1);
        assertEq(lottery.pendingReserved(1), 3, "three spins, three reservations");

        vm.expectRevert(SpinLottery.InsufficientPrizes.selector);
        lottery.spin(10, 1);
        assertEq(lottery.pendingReserved(1), 3, "a full pool is still enforced");
    }
}
