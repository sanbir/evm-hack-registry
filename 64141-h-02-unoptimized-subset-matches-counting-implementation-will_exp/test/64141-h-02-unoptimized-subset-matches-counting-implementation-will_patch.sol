// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _countSubsetMatches generates
// the subsets of the winning normal balls once per tier, before the bonusball loop, and
// reuses them for every bonusball (the caching fix recommended in Code4rena 2025-11-megapot
// H-02). Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/64141-h-02-unoptimized-subset-matches-counting-implementation-will.sol";

/// Test-only host for the patched library: lets the test fill comboCounts and read the
/// match arrays, and keeps the original (uncached) loop as a reference implementation.
contract TrackerHarness {
    TicketComboTracker.Tracker internal t;

    function configure(uint8 bonusballMax, uint8 normalTiers) external {
        TicketComboTracker.init(t, bonusballMax, normalTiers);
    }

    function setCount(uint8 bonusball, uint256 subset, uint256 count, uint256 dupCount) external {
        t.comboCounts[bonusball][subset] = TicketComboTracker.ComboCount(count, dupCount);
    }

    /// Patched library code under test.
    function patchedCount(uint256 bitVector, uint8 bonusball)
        external
        view
        returns (uint256[] memory, uint256[] memory)
    {
        return TicketComboTracker.countTierMatchesWithBonusball(t, bitVector, bonusball);
    }

    /// The vulnerable loop exactly as the original file has it (generateSubsets per bonusball).
    function originalCount(uint256 bitVector, uint8 bonusball)
        external
        view
        returns (uint256[] memory matches, uint256[] memory dupMatches)
    {
        matches = new uint256[]((t.normalTiers + 1) * 2);
        dupMatches = new uint256[]((t.normalTiers + 1) * 2);
        for (uint8 i = 1; i <= t.bonusballMax; i++) {
            for (uint8 k = 1; k <= t.normalTiers; k++) {
                uint256[] memory subsets = Combinations.generateSubsets(bitVector, k);
                for (uint256 l = 0; l < subsets.length; l++) {
                    if (i == bonusball) {
                        matches[(k * 2) + 1] += t.comboCounts[i][subsets[l]].count;
                        dupMatches[k * 2 + 1] += t.comboCounts[i][subsets[l]].dupCount;
                    } else {
                        matches[(k * 2)] += t.comboCounts[i][subsets[l]].count;
                        dupMatches[k * 2] += t.comboCounts[i][subsets[l]].dupCount;
                    }
                }
            }
        }
    }
}

// Patch verification for finding 64141 (Megapot H-02, settlement gas DoS).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64141-h-02-unoptimized-subset-matches-counting-implementation-will_exp.sol::test_exploit
// (sample 2,265,411 gas at bonusballMax=8, extrapolated 36,529,704 > 25M).
//
// Run offline: forge test --offline -vv
contract MegapotSubsetGasPatchTest is Test {
    uint256 constant WINNING = 0x3E0;
    uint256 constant BASE_TX_GAS = 25_000_000;

    /// Same attack, patched code: the extrapolated settlement gas stays under Base's 25M
    /// limit, so the PoC's own harm check fails; a direct settlement at the real
    /// bonusballMax=129 also fits in one Base transaction.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("DoS not demonstrated: under Base gas limit"));
        e.run();
        assertEq(e.extrapolatedGas(), 0, "attack rolled back");

        // The same sample, measured outside the reverting run()
        JackpotSettlement s = new JackpotSettlement();
        s.configure(e.SAMPLE_BONUS(), e.NORMAL_TIERS());
        uint256 sampleGas = s.settleDrawing(WINNING, 1);
        uint256 extrapolated = (sampleGas / e.SAMPLE_BONUS()) * e.REAL_BONUS();
        emit log_named_uint("patched sample gas (bonusballMax=8)", sampleGas);
        emit log_named_uint("patched extrapolated gas (bonusballMax=129)", extrapolated);
        assertLt(extrapolated, BASE_TX_GAS, "extrapolation under Base limit");

        // No extrapolation: run the settlement at the real bonusballMax
        s.configure(e.REAL_BONUS(), e.NORMAL_TIERS());
        uint256 realGas = s.settleDrawing(WINNING, 1);
        emit log_named_uint("patched measured gas (bonusballMax=129)", realGas);
        assertLt(realGas, BASE_TX_GAS, "settlement at bonusballMax=129 fits in a Base tx");
    }

    /// The cached loop counts exactly what the original loop counts: same matches and
    /// dupMatches for the drawn bonusball and for every other bonusball.
    function test_patched_matchCountsUnchanged() public {
        TrackerHarness h = new TrackerHarness();
        h.configure(6, 5);

        // Tickets on bonusballs 1..6 that contain subsets of the winning balls
        for (uint8 b = 1; b <= 6; b++) {
            for (uint8 k = 1; k <= 5; k++) {
                uint256[] memory subs = Combinations.generateSubsets(WINNING, k);
                for (uint256 l = 0; l < subs.length; l++) {
                    if ((l + b + k) % 3 == 0) continue; // leave some subsets empty
                    h.setCount(b, subs[l], uint256(b) * 100 + k * 10 + l, uint256(b) + k);
                }
            }
        }

        // Hand-check one cell: tier 1 for the drawn bonusball 3 (subsets l = 0..2, k = 1)
        // count = b*100 + k*10 + l: l=0 -> 310 ; l=1 -> 311 ; l=2: (2+3+1)%3=0 -> empty
        (uint256[] memory m, uint256[] memory d) = h.patchedCount(WINNING, 3);
        assertEq(m[3], 310 + 311, "tier-1 matches on the drawn bonusball");
        assertEq(d[3], 4 + 4, "tier-1 dup matches on the drawn bonusball");

        for (uint8 drawn = 1; drawn <= 6; drawn++) {
            (uint256[] memory pm, uint256[] memory pd) = h.patchedCount(WINNING, drawn);
            (uint256[] memory om, uint256[] memory od) = h.originalCount(WINNING, drawn);
            assertEq(pm.length, 12, "matches length");
            for (uint256 j = 0; j < pm.length; j++) {
                assertEq(pm[j], om[j], "matches equal original");
                assertEq(pd[j], od[j], "dupMatches equal original");
            }
        }
    }
}
