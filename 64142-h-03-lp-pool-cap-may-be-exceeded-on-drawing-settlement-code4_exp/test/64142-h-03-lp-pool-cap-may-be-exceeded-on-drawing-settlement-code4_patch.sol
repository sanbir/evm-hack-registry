// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): processDrawingSettlement clamps
// newLPValue to the same pool cap the deposit path enforces (min(lpPoolCap, governancePoolCap)),
// as the Code4rena H-03 recommendation asks. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/64142-h-03-lp-pool-cap-may-be-exceeded-on-drawing-settlement-code4.sol";

// Patch verification for finding 64142 (Megapot H-03, LP pool cap exceeded on drawing settlement).
// The control (the cap is exceeded on the original code) is the PoC's own test,
// test/64142-h-03-lp-pool-cap-may-be-exceeded-on-drawing-settlement-code4_exp.sol.
//
// Run offline: forge test --offline -vv
contract MegapotPoolCapPatchTest is Test {
    uint256 constant GOV_CAP = 630_000e6;
    uint256 constant EARNINGS = 30_000e6;

    /// Same attack, patched LP manager: the no-winner settlement at the cap is clamped to the cap,
    /// so the exploit's harm check reverts and no drawing ever carries an LP value above the cap.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        JackpotLPManager lpm = exploit.lpManager();
        Jackpot jackpot = exploit.jackpot();

        vm.expectRevert(bytes("harm not demonstrated: pool cap not exceeded"));
        exploit.run();

        // The revert rolls back the run; replay the same settlement through the Jackpot (the only
        // caller the LP manager accepts) to assert the state the patched code produces.
        jackpot.setupAndSettle(1, GOV_CAP, EARNINGS);

        uint256 newLP = jackpot.lastNewLPValue();
        console.log("patched newLPValue (USDC 6d):", newLP);
        assertEq(newLP, GOV_CAP, "settled LP value clamped to the cap");
        assertLe(newLP, lpm.governancePoolCap(), "governance cap holds");
        assertLe(newLP, lpm.lpPoolCap(), "calculated cap holds");
        assertEq(lpm.getLPDrawingState(2).lpPoolTotal, GOV_CAP, "next drawing starts at the cap, not above");
    }

    /// Settlement below the cap is unchanged: earnings, winnings and fees still flow into the
    /// next drawing's LP value exactly as before.
    function test_patched_settlementBelowCapUnchanged() public {
        Jackpot jackpot = new Jackpot();
        JackpotLPManager lpm = new JackpotLPManager(address(jackpot), GOV_CAP, GOV_CAP);
        jackpot.setLpManager(lpm);

        // No-winner draw well below the cap: all earnings go to the LPs.
        jackpot.setupAndSettle(1, 500_000e6, EARNINGS);
        assertEq(jackpot.lastNewLPValue(), 530_000e6, "earnings credited below the cap");
        assertEq(lpm.getLPDrawingState(2).lpPoolTotal, 530_000e6, "next drawing LP total");

        // Winnings and fees still reduce the LP value (call the manager as the Jackpot).
        vm.prank(address(jackpot));
        (uint256 v,) = lpm.processDrawingSettlement(2, 10_000e6, 25_000e6, 1_000e6);
        assertEq(v, 530_000e6 + 10_000e6 - 25_000e6 - 1_000e6, "losses and fees applied");
        assertEq(lpm.getLPDrawingState(3).lpPoolTotal, 514_000e6, "persisted for drawing 3");

        // Exactly reaching the cap is allowed; only the part above it is clipped.
        jackpot.setupAndSettle(4, GOV_CAP - EARNINGS, EARNINGS);
        assertEq(jackpot.lastNewLPValue(), GOV_CAP, "reaching the cap exactly is fine");

        // The cap is the lower of the calculated and governance caps, like the deposit check.
        Jackpot j2 = new Jackpot();
        JackpotLPManager lpm2 = new JackpotLPManager(address(j2), GOV_CAP, 600_000e6);
        j2.setLpManager(lpm2);
        j2.setupAndSettle(1, 590_000e6, EARNINGS);
        assertEq(j2.lastNewLPValue(), 600_000e6, "clamped to the lower calculated cap");

        // Only the Jackpot can settle.
        vm.expectRevert(bytes("only jackpot"));
        lpm.processDrawingSettlement(5, 0, 0, 0);
    }
}
