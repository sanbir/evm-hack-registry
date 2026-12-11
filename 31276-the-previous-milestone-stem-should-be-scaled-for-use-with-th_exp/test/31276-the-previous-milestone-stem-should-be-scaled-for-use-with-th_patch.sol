// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the upgrade step in
// BeanstalkSilo.seedLegacy multiplies the legacy (truncated, 4-decimal) milestone stem
// by 1e6, as Beanstalk's BIP-39 init script (InitBipSeedGauge) does. The reference
// correctTip() no longer re-scales the now-untruncated stored stem. stemTipForToken and
// the Exploit are byte-for-byte the vulnerable file.
import "../patch/src/test/31276-the-previous-milestone-stem-should-be-scaled-for-use-with-th.sol";

// Patch verification for finding 31276 (legacy milestone stem not scaled at the
// seed-gauge upgrade). The control (the 99,999,900-unit deficit on the original code) is
// the PoC's own test, test/31276-the-previous-milestone-stem-should-be-scaled-for-use-with-th_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding31276PatchTest is Test {
    // Storage slots of BeanstalkSilo (four int256 state variables, in declaration order).
    bytes32 internal constant SLOT_CURRENT_SEASON = bytes32(uint256(2));

    int256 internal constant LEGACY_STEM = 100; // pre-upgrade milestone stem, 4 decimals
    int256 internal constant PER_SEASON = 1_000_000; // untruncated stalk earned per season

    /// Same run, patched silo: the legacy stem is scaled at the upgrade, so the stem tip has
    /// no deficit and the exploit's check that it found one reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BeanstalkSilo silo = e.silo();

        vm.expectRevert(bytes("decimal mismatch absent"));
        e.run();

        // The run was rolled back: the silo is still unseeded.
        assertEq(silo.milestoneStem(), 0, "rolled back");

        // The same upgrade state the exploit builds, now with the scaled stem.
        silo.seedLegacy();
        int256 tip = silo.stemTipForToken();
        assertEq(silo.milestoneStem(), LEGACY_STEM * 1e6, "legacy stem stored at 1e6 scale");
        assertEq(tip, LEGACY_STEM * 1e6 + PER_SEASON, "100e6 + one season of 1e6");
        assertEq(tip, 101_000_000, "stem tip");
        assertEq(silo.correctTip() - tip, 0, "no grown-stalk deficit");
        console2.log("patched stemTipForToken");
        console2.log(tip);
    }

    /// The patched stem tip keeps growing by stalkEarnedPerSeason per season, and in
    /// truncated (4-decimal) units it equals what the pre-upgrade formula
    /// milestoneStem + stalkEarnedPerSeason * seasons / 1e6 gave: no grown stalk is lost.
    function test_patched_stemTipGrowsAndMatchesLegacyPrecision() public {
        BeanstalkSilo silo = new BeanstalkSilo();
        assertEq(silo.stemTipForToken(), 0, "unseeded");

        silo.seedLegacy();
        for (int256 season = 2; season <= 6; season++) {
            vm.store(address(silo), SLOT_CURRENT_SEASON, bytes32(uint256(season)));
            int256 seasons = season - 1; // milestoneSeason = 1
            int256 tip = silo.stemTipForToken();
            assertEq(tip, LEGACY_STEM * 1e6 + PER_SEASON * seasons, "untruncated tip");
            assertEq(tip / 1e6, LEGACY_STEM + (PER_SEASON * seasons) / 1e6, "legacy 4-decimal tip");
            assertEq(silo.correctTip(), tip, "reference agrees");
        }
        console2.log("tip after 5 seasons");
        console2.log(silo.stemTipForToken());
    }
}
