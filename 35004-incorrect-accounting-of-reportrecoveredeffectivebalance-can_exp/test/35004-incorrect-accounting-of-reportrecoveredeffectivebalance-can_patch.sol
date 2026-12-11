// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CasimirManager.finalizeReport
// adds reportRecoveredEffectiveBalance to rewards, as Cyfrin's recommendation asks.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the run
// it performs.
import "../patch/src/test/35004-incorrect-accounting-of-reportrecoveredeffectivebalance-can.sol";

// Patch verification for finding 35004 (finalizeReport leaves the recovered effective
// balance out of rewards and underflows on the period-2 withdrawal).
// The control (finalizeReport underflows on the original code) is the PoC's own test,
// test/35004-incorrect-accounting-of-reportrecoveredeffectivebalance-can_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35004PatchTest is Test {
    // CasimirManager storage slots (forge inspect CasimirManager storage-layout).
    uint256 internal constant SLOT_RECOVERED = 0;
    uint256 internal constant SLOT_WITHDRAWAL = 6;

    /// Same run, patched manager: finalizeReport no longer underflows, so the exploit's
    /// check that the report was bricked fails. On the same period-2 inputs the report
    /// finalizes with a 0 balance.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CasimirManager m = e.manager();

        vm.expectRevert(bytes("finalized"));
        e.run();

        // The run was rolled back: nothing was recorded as bricked.
        assertFalse(e.bricked(), "not bricked");

        // The same period-2 state the exploit loads now finalizes.
        m.loadPeriod2();
        m.finalizeReport();
        assertTrue(m.finalized(), "report finalized");
        assertEq(m.latestActiveBalanceAfterFee(), 0, "32.1 + 64.1 - 64.2 - 32 = 0");
        console2.log("patched latestActiveBalanceAfterFee");
        console2.log(m.latestActiveBalanceAfterFee());
    }

    /// The patched finalizeReport gives the result of the report's corrected column
    /// (rewards 64.2, change 64.1, final balance 0), the same as finalizeReportFixed.
    function test_patched_finalizeMatchesCorrectedFormula() public {
        CasimirManager a = new CasimirManager();
        a.loadPeriod2();
        a.finalizeReport();

        CasimirManager b = new CasimirManager();
        b.loadPeriod2();
        uint256 expected = b.finalizeReportFixed();

        assertEq(a.latestActiveBalanceAfterFee(), expected, "same as the corrected formula");
        assertEq(expected, 0, "corrected column ends at 0");
        assertTrue(a.finalized(), "finalized");
    }

    /// With no slash recovery the patched function is unchanged: rewards stay 64 ETH, and
    /// a 31.8 ETH withdrawal (the effective balance actually withdrawn without operator
    /// cover) leaves 0. The recovery is only added when there is one.
    function test_patched_noRecoveryUnchanged() public {
        CasimirManager m = new CasimirManager();
        m.loadPeriod2();
        vm.store(address(m), bytes32(SLOT_RECOVERED), bytes32(uint256(0)));
        vm.store(address(m), bytes32(SLOT_WITHDRAWAL), bytes32(uint256(31.8 ether)));

        m.finalizeReport();
        assertTrue(m.finalized(), "finalized");
        assertEq(m.latestActiveBalanceAfterFee(), 0, "32.1 + 63.9 - 64.2 - 31.8 = 0");
    }
}
