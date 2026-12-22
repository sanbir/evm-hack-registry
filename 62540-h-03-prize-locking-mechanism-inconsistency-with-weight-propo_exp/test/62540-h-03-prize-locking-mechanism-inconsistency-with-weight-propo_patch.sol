// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SpinLottery.lockPrizesForSpin()
// reserves one prize in every active rarity, and fulfillRandomness() releases the spin's
// other reservations after awarding the drawn one. Everything else, including the
// verbatim calculateSpinCost()/determineRarity() and the Exploit, is byte-for-byte the
// vulnerable file.
import {Exploit, SpinLottery, MarkerToken} from "../patch/src/test/62540-h-03-prize-locking-mechanism-inconsistency-with-weight-propo.sol";

// Patch verification for finding 62540 (RipIt H-03, prize lock vs. weight proportions).
// The control (the higher-rarity spin cannot settle on the original code) is the PoC's own
// test, test/62540-h-03-prize-locking-mechanism-inconsistency-with-weight-propo_exp.sol.
//
// Run: forge test --offline -vv   (local deploy, no fork)
contract Finding62540PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    // Same VRF values as the Exploit: 85 % 100 lands on rarity 2, 10 % 100 on rarity 1.
    uint256 internal constant HIGH_RARITY_RANDOM = 85;
    uint256 internal constant LOW_RARITY_RANDOM = 10;
    // 95 % 100 lands on rarity 3 (cumulative weights 80 / 90 / 100).
    uint256 internal constant TOP_RARITY_RANDOM = 95;

    function _configure(SpinLottery lottery) internal {
        // The finding's 80% / 10% / 10% split, same prices as the Exploit.
        lottery.setRarity(1, true, 1e18, 80);
        lottery.setRarity(2, true, 5e18, 10);
        lottery.setRarity(3, true, 10e18, 10);
    }

    /// Same attack, patched code: prizeCount = 1 now locks 1:1:1, so the Exploit's own
    /// "lock not 1:0:0" precondition check fails and run() reverts. No spin is left
    /// unsettleable and no stuck spin cost is recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MarkerToken marker = e.marker();

        vm.expectRevert(bytes("lock not 1:0:0"));
        e.run();

        assertEq(marker.balanceOf(SINK), 0, "no stuck spin cost recorded");
        assertFalse(e.settlementReverted(), "no settlement reverted");
        assertEq(e.spinCost(), 0, "run() rolled back");
    }

    /// The exact step the exploit relies on, without its precondition check: the same
    /// 80/10/10 config, prizeCount = 1, and the same VRF value 85 that maps to rarity 2.
    /// On the patched lock this spin settles instead of reverting with PrizeNotLocked.
    function test_patched_higherRaritySpinSettles() public {
        SpinLottery lottery = new SpinLottery();
        _configure(lottery);
        uint256 spinCost = lottery.calculateSpinCost(100, 1);
        assertEq(spinCost, 23e15, "spin cost unchanged by the fix");

        lottery.lockPrizesForSpin(1);
        assertEq(lottery.lockedPrizes(1), 1, "rarity 1 backed");
        assertEq(lottery.lockedPrizes(2), 1, "rarity 2 backed");
        assertEq(lottery.lockedPrizes(3), 1, "rarity 3 backed");

        uint8 rarity = lottery.fulfillRandomness(HIGH_RARITY_RANDOM);
        assertEq(rarity, 2, "the higher-rarity spin settles");
        emit log_named_uint("settled rarity for VRF value 85", rarity);

        // Every reservation of this spin is released after settlement.
        assertEq(lottery.lockedPrizes(1), 0, "rarity 1 released");
        assertEq(lottery.lockedPrizes(2), 0, "rarity 2 awarded");
        assertEq(lottery.lockedPrizes(3), 0, "rarity 3 released");
    }

    /// The lottery still works: every rarity can be drawn and settled, locks never leak
    /// across spins, an inactive rarity is neither locked nor drawn, and a spin that was
    /// never locked still cannot settle.
    function test_patched_spinsSettleForEveryRarity() public {
        SpinLottery lottery = new SpinLottery();
        _configure(lottery);

        uint256[3] memory randoms = [LOW_RARITY_RANDOM, HIGH_RARITY_RANDOM, TOP_RARITY_RANDOM];
        for (uint256 k = 0; k < 3; k++) {
            lottery.lockPrizesForSpin(1);
            assertEq(lottery.fulfillRandomness(randoms[k]), uint8(k + 1), "drawn rarity");
            for (uint8 r = 1; r <= 3; r++) {
                assertEq(lottery.lockedPrizes(r), 0, "no leaked reservation");
            }
        }

        // Two spins in flight: two reservations per rarity, each settlement releases one set.
        lottery.lockPrizesForSpin(1);
        lottery.lockPrizesForSpin(1);
        assertEq(lottery.lockedPrizes(3), 2, "two spins reserve two top prizes");
        assertEq(lottery.fulfillRandomness(TOP_RARITY_RANDOM), 3, "first spin settles");
        assertEq(lottery.fulfillRandomness(LOW_RARITY_RANDOM), 1, "second spin settles");
        assertEq(lottery.lockedPrizes(1) + lottery.lockedPrizes(2) + lottery.lockedPrizes(3), 0, "all released");

        // Deactivate rarity 3: it is no longer locked, and the draw cannot reach it.
        lottery.setRarity(3, false, 10e18, 10);
        lottery.lockPrizesForSpin(1);
        assertEq(lottery.lockedPrizes(3), 0, "inactive rarity not locked");
        assertEq(lottery.fulfillRandomness(85), 2, "85 % 90 still lands on rarity 2");

        // A spin with no lock at all still cannot settle.
        vm.expectRevert(bytes("PrizeNotLocked"));
        lottery.fulfillRandomness(LOW_RARITY_RANDOM);
    }
}
