// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {Exploit, SpinLottery} from
    "../patch/src/test/62541-h-04-dos-risk-from-pending-prize-locking-mechanism-pashov-au.sol";

/// Patched SpinLottery: calculatePendingPrizesForRarity no longer forces a minimum of 1
/// reserved prize when the weighted allocation rounds down to 0.
/// The control (attack succeeds on the original code) is the PoC's own test in
/// 62541-h-04-dos-risk-from-pending-prize-locking-mechanism-pashov-au_exp.sol.
contract PendingPrizeLockingPatchTest is Test {
    uint8 internal constant COMMON = 1;
    uint8 internal constant RARE = 2;

    function _lottery() internal returns (SpinLottery lottery) {
        lottery = new SpinLottery();
        // Same configuration as the exploit: abundant common tier, one scarce rare prize.
        lottery.configureRarity(COMMON, true, 95, 0.01 ether, 1000);
        lottery.configureRarity(RARE, true, 5, 1 ether, 1);
    }

    /// Same Exploit, same calls: the min-guarantee no longer locks the scarce prize, UserB's
    /// spin goes through, and the exploit's own harm check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("scarce prize should be locked"));
        e.run();

        // Nothing recorded: no locked prize, no DoS flag, no marker deployed.
        assertEq(e.lockedScarcePrizes(), 0, "no scarce prize locked");
        assertFalse(e.userBReverted(), "no DoS recorded");
        assertEq(e.markerAddr(), address(0), "no harm marker");
    }

    /// The attack steps one by one on the patched contract: the scarce prize stays free and
    /// the next user's spin succeeds.
    function test_patched_nextUserCanSpin() public {
        SpinLottery lottery = _lottery();

        // UserA: (2 * 5) / 100 = 0 for the rare tier -> nothing reserved there.
        lottery.spin(2);
        assertEq(lottery.pendingCountOf(RARE), 0, "scarce prize not locked");
        assertEq(lottery.pendingCountOf(COMMON), 1, "common tier reserves its weighted share");

        // UserB: no InsufficientPrizes, the spin is served.
        lottery.spin(2);
        assertEq(lottery.pendingCountOf(RARE), 0, "scarce prize still free");
        assertEq(lottery.pendingCountOf(COMMON), 2, "UserB's common prize reserved");
    }

    /// Weighted reservations still work: a spin large enough to earn a rare prize reserves it,
    /// and the availability check still refuses to over-reserve the scarce tier.
    function test_patched_weightedReservationStillWorks() public {
        SpinLottery lottery = _lottery();

        // 20 prizes: common (20 * 95) / 100 = 19, rare (20 * 5) / 100 = 1.
        assertEq(lottery.calculatePendingPrizesForRarity(20, COMMON), 19);
        assertEq(lottery.calculatePendingPrizesForRarity(20, RARE), 1);
        lottery.spin(20);
        assertEq(lottery.pendingCountOf(COMMON), 19, "common reserved by weight");
        assertEq(lottery.pendingCountOf(RARE), 1, "rare reserved by weight");

        // The one rare prize is now genuinely reserved: another 20-prize spin cannot take it.
        vm.expectRevert(SpinLottery.InsufficientPrizes.selector);
        lottery.spin(20);

        // Small spins that do not earn a rare prize are still served.
        lottery.spin(2);
        assertEq(lottery.pendingCountOf(COMMON), 20, "small spin served");
        assertEq(lottery.pendingCountOf(RARE), 1, "rare reservation unchanged");
    }
}
