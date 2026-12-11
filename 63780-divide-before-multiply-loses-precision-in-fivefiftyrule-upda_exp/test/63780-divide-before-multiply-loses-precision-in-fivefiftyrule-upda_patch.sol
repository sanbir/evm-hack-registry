// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FiveFiftyRule._updateEntityAllowance
// computes REMORA_PERCENT_DENOMINATOR * amount / equity (multiply first), the order Remora
// shipped in commit de9a89a. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/63780-divide-before-multiply-loses-precision-in-fivefiftyrule-upda.sol";

// Patch verification for finding 63780 (div-before-mul in FiveFiftyRule._updateEntityAllowance).
// The control (the allowance is left too high on the original code) is the PoC's own test,
// test/63780-divide-before-multiply-loses-precision-in-fivefiftyrule-upda_exp.sol.
//
// Run offline: forge test --offline -vv
contract FiveFiftyDivBeforeMulPatchTest is Test {
    uint64 internal constant TOTAL_SUPPLY = 10_000_000;
    uint32 internal constant CAP_PERCENT = 100_000;
    uint64 internal constant EQUITY_MU = 333_334;
    uint64 internal constant ENTITY_BAL = 1_500_000;
    uint64 internal constant CATALYST_BAL = 700_000;

    // 10_000_000 * 1e6 * 100_000 / 333_334, as computed by Exploit.run()
    uint64 internal constant ALLOWANCE = 2_999_994_000_011;
    // 1e6 * 1_500_000 / 333_334 (exact delta, rounded down once)
    uint256 internal constant CORRECT_DELTA = 4_499_991;
    // (1e6 / 333_334) * 1_500_000 = 2 * 1_500_000 (what the vulnerable code subtracts)
    uint256 internal constant BUGGY_DELTA = 3_000_000;

    /// Same run, patched rule: the entity's allowance is reduced by the full 4_499_991, so the
    /// exploit's check that the residual allowance is inflated fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FiveFiftyRule rule = e.rule();

        vm.expectRevert(bytes("allowance not inflated vs correct math"));
        e.run();

        // The run was rolled back: no entity was created, no balances recorded.
        (address cat, uint64 eq, uint64 allowance) = rule.entityData(e.ENTITY());
        assertEq(cat, address(0), "no entity");
        assertEq(eq, 0, "no equity");
        assertEq(allowance, 0, "no allowance");

        // Replay the same steps on the patched rule: the residual allowance is the correct one,
        // not the 1_499_991 higher value the vulnerable code leaves behind.
        rule.setTotalSupply(TOTAL_SUPPLY);
        rule.setMaxPercentIndividual(e.CATALYST(), CAP_PERCENT);
        rule.createEntity(e.ENTITY(), e.CATALYST(), EQUITY_MU, ALLOWANCE, e.OTHER());
        rule.entityReceive(e.ENTITY(), ENTITY_BAL);

        (,, uint64 remaining) = rule.entityData(e.ENTITY());
        assertEq(remaining, ALLOWANCE - CORRECT_DELTA, "allowance reduced by the exact delta");
        assertEq(uint256(remaining), 2_999_989_500_020, "residual allowance");
        assertLt(uint256(remaining), uint256(ALLOWANCE) - BUGGY_DELTA, "below the vulnerable residual");
        console2.log("patched residual allowance", remaining);
        console2.log("vulnerable residual would be", uint256(ALLOWANCE) - BUGGY_DELTA);
    }

    /// The patched allowance update still works for honest entity buys: the reduction equals
    /// amount * 1e6 / equity for every equity (divisor-friendly or not), repeated buys add up,
    /// and a buy larger than the remaining allowance clamps it to zero.
    function test_patched_entityAllowanceReducedExactly() public {
        FiveFiftyRule rule = new FiveFiftyRule();
        address entity = address(0xE1);
        address catalyst = address(0xCA);

        // Divisor-friendly equity (25%): same result as before the fix, 4 * amount.
        rule.createEntity(entity, catalyst, 250_000, 10_000_000, address(0));
        rule.entityReceive(entity, 1_000_000);
        (,, uint64 a1) = rule.entityData(entity);
        assertEq(a1, 6_000_000, "25% equity: 1_000_000 tokens use 4_000_000 allowance");

        // Non-divisor equity (1/3): the reduction is 3 * amount (minus rounding), not 2 * amount.
        address entity2 = address(0xE2);
        rule.createEntity(entity2, catalyst, EQUITY_MU, ALLOWANCE, address(0));
        rule.entityReceive(entity2, 750_000);
        rule.entityReceive(entity2, 750_000);
        (,, uint64 a2) = rule.entityData(entity2);
        uint256 perBuy = uint256(1_000_000) * 750_000 / EQUITY_MU; // 2_249_995
        assertEq(perBuy, 2_249_995, "per-buy delta");
        assertEq(uint256(a2), uint256(ALLOWANCE) - 2 * perBuy, "two buys reduce by the sum");
        assertEq(rule.correctDelta(EQUITY_MU, 750_000), perBuy, "matches the reference formula");

        (bool isEntity, uint64 lastBalance,) = rule.individualData(entity2);
        assertTrue(isEntity, "entity flag");
        assertEq(lastBalance, 1_500_000, "balance recorded");

        // A buy that needs more than the remaining allowance clamps it to zero.
        address entity3 = address(0xE3);
        rule.createEntity(entity3, catalyst, 500_000, 1_000, address(0));
        rule.entityReceive(entity3, 1_000);
        (,, uint64 a3) = rule.entityData(entity3);
        assertEq(a3, 0, "clamped to zero");
    }
}
