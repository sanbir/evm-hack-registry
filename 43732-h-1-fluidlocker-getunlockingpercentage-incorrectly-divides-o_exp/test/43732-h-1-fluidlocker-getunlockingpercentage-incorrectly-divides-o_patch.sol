// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contract (patch/fix.diff): run() now evaluates the
// unlocking-percentage formula Superfluid shipped in commit f7c91a5
// (2_000 + 8_000 * sqrt(unlockPeriod * S) / sqrt(540 days * S)), instead of
// hardcoding the 80% penalty the extra `/ _SCALER` produced. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o.sol";

// Patch verification for finding 43732 (H-1: FluidLocker::_getUnlockingPercentage
// divides the sqrt term by S, so every vest unlock pays a 80% penalty).
// The control (the 80% vs 20% mismatch on the original code) is the PoC's own test,
// test/43732-h-1-fluidlocker-getunlockingpercentage-incorrectly-divides-o_exp.sol.
//
// Run offline: forge test --offline -vv

/// The shipped formula on its own, with the unlock period as a parameter. The PoC's
/// model has no honest entry point (run() always uses 540 days), so the curve is
/// checked here with the same expression as the patched line.
contract UnlockingCurve {
    uint256 internal constant S = 1e18;

    function unlockingPercentageBP(uint256 unlockPeriod) external pure returns (uint256) {
        return 2_000 + ((8_000 * _sqrt(unlockPeriod * S)) / _sqrt(540 days * S));
    }

    function _sqrt(uint256 x) internal pure returns (uint256 y) {
        if (x == 0) return 0;
        uint256 z = (x + 1) / 2;
        y = x;
        while (z < y) {
            y = z;
            z = (x / z + z) / 2;
        }
    }
}

contract Finding43732PatchTest is Test {
    /// Same run, patched code: at 540 days the formula returns 10_000 BP (100% unlock,
    /// 0% penalty), matching the intended value, so the run's check that the formula
    /// is still wrong reverts with "formula fixed".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("formula fixed"));
        e.run();

        // The run was rolled back: no 80% penalty was recorded.
        assertEq(e.buggyPenalty(), 0, "no unlocking percentage recorded");
        assertEq(e.expectedPenalty(), 0, "no expected value recorded");
        assertFalse(e.harmed(), "no mismatch recorded");

        UnlockingCurve c = new UnlockingCurve();
        uint256 atMax = c.unlockingPercentageBP(540 days);
        assertEq(atMax, 10_000, "540 days unlocks 100%");
        assertEq(10_000 - atMax, 0, "540 days penalty is 0");
        console2.log("vulnerable unlocking BP (always)", uint256(2_000));
        console2.log("patched unlocking BP at 540 days", atMax);
        console2.log("vulnerable penalty BP", uint256(8_000));
        console2.log("patched penalty BP at 540 days", 10_000 - atMax);
    }

    /// Honest unlocks follow the shipped curve: 20% at period 0, the protocol's
    /// published vectors through 540 days, and a 0% penalty only at the max period.
    function test_patched_unlockingCurveMatchesShippedFormula() public {
        UnlockingCurve c = new UnlockingCurve();
        assertEq(c.unlockingPercentageBP(0), 2_000, "period 0: 20% floor");
        assertEq(c.unlockingPercentageBP(7 days), 2_910, "7 days");
        assertEq(c.unlockingPercentageBP(30 days), 3_885, "30 days");
        assertEq(c.unlockingPercentageBP(90 days), 5_265, "90 days");
        assertEq(c.unlockingPercentageBP(180 days), 6_618, "180 days");
        assertEq(c.unlockingPercentageBP(540 days), 10_000, "540 days");

        // Longer vest, smaller penalty. The extra `/ S` is gone, so the sqrt term
        // is no longer truncated to 0.
        assertGt(c.unlockingPercentageBP(30 days), c.unlockingPercentageBP(7 days), "30d > 7d");
        assertGt(c.unlockingPercentageBP(540 days), c.unlockingPercentageBP(180 days), "540d > 180d");
        assertEq(10_000 - c.unlockingPercentageBP(7 days), 7_090, "7 days penalty");
        assertEq(10_000 - c.unlockingPercentageBP(540 days), 0, "max-period penalty");
    }
}
