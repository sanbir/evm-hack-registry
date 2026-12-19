// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contract (patch/fix.diff): getUnlockingPercentage
// uses the formula Superfluid shipped in sup-token commit f7c91a5, with 540 days
// in the denominator. run() still uses the report's 540-day period and still
// requires the percentage to exceed 10000.
import "../patch/src/test/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5.sol";

// Patch verification for finding 43733 (540 used instead of 540 days).
// The control (the hardcoded 12000 is stored on the original code) is the PoC's
// own test, test/43733-h-2-fluidlocker-getunlockingpercentage-uses-540-instead-of-5_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43733PatchTest is Test {
    /// Same run, patched formula: 540 days yields 10000 BP, not 12000, so the
    /// require that the percentage exceeded 100% reverts and nothing is stored.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("period bounded"));
        e.run();

        assertEq(e.unlockingPercentage(), 0, "rolled back");
        assertFalse(e.harmed(), "not marked");

        uint256 pct = e.getUnlockingPercentage(540 days);
        assertEq(pct, 10000, "540 days is 100%");
        assertLe(pct, 10000, "within 100%");
        console2.log("patched 540-day percentage", pct);
    }

    /// Honest unlock periods stay inside the protocol's tested range: 7 days is
    /// 2910 BP, 540 days is 10000 BP, and no period in between exceeds 100%.
    function test_patched_unlockingPercentageStaysWithin100Percent() public {
        Exploit e = new Exploit();

        assertEq(e.getUnlockingPercentage(7 days), 2910, "7 days");
        assertEq(e.getUnlockingPercentage(30 days), 3885, "30 days");
        assertEq(e.getUnlockingPercentage(90 days), 5265, "90 days");
        assertEq(e.getUnlockingPercentage(180 days), 6618, "180 days");
        assertEq(e.getUnlockingPercentage(540 days), 10000, "540 days");

        uint256[5] memory periods = [uint256(7 days), 30 days, 90 days, 180 days, 540 days];
        for (uint256 i; i < periods.length; ++i) {
            uint256 pct = e.getUnlockingPercentage(periods[i]);
            assertGe(pct, 2910, "not below the 7-day floor");
            assertLe(pct, 10000, "not above 100%");
        }
        console2.log("540-day percentage", e.getUnlockingPercentage(540 days));
        console2.log("7-day percentage", e.getUnlockingPercentage(7 days));
    }
}
