// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FiveFiftyRule's
// _updateEntityAllowance only touches entities the transferring party (`from` /
// `to`) is part of, as Cyfrin recommended. Everything else is the vulnerable file
// byte-for-byte, including the Exploit and the attack it runs.
import "../patch/src/test/63781-updating-the-entity-allowance-when-the-individual-belongs-to.sol";

// Patch verification for finding 63781 (Remora FiveFiftyRule entity allowance).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63781-updating-the-entity-allowance-when-the-individual-belongs-to_exp.sol.
//
// Run offline: forge test --offline -vv
contract RemoraFiveFiftyEntityAllowancePatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    address internal constant INVESTOR_A = address(0xA1);
    address internal constant INVESTOR_B = address(0xB2);
    address internal constant INVESTOR_C = address(0xC3);
    address internal constant INVESTOR_D = address(0xD4);
    address internal constant ENTITY_A = address(0xE1);
    address internal constant ENTITY_B = address(0xE2);
    address internal constant ENTITY_C = address(0xE3);
    address internal constant ENTITY_D = address(0xE4);
    address internal constant NEUTRAL = address(0xFF);

    uint256 internal constant GROUP_A = 1;
    uint256 internal constant GROUP_B = 2;
    uint256 internal constant AMOUNT = 1000;
    uint64 internal constant INITIAL_ALLOWANCE = 1_000_000;

    // The finding's table, identical to the Exploit's _configure().
    function _build(FiveFiftyRule fr) internal {
        fr.setIndividual(INVESTOR_A, false, 1, GROUP_A);
        fr.setIndividual(INVESTOR_B, false, 3, GROUP_A);
        fr.setIndividual(INVESTOR_C, false, 0, GROUP_B);
        fr.setIndividual(INVESTOR_D, false, 0, GROUP_B);

        address[] memory gA = new address[](2);
        gA[0] = INVESTOR_A;
        gA[1] = INVESTOR_B;
        fr.setGroup(GROUP_A, 4, gA);
        address[] memory gB = new address[](2);
        gB[0] = INVESTOR_C;
        gB[1] = INVESTOR_D;
        fr.setGroup(GROUP_B, 0, gB);

        fr.setEntity(ENTITY_A, INITIAL_ALLOWANCE, INVESTOR_B, 5000);
        fr.setEntity(ENTITY_B, INITIAL_ALLOWANCE, INVESTOR_B, 5000);
        fr.setEntity(ENTITY_C, INITIAL_ALLOWANCE, INVESTOR_A, 5000);
        fr.setEntity(ENTITY_D, INITIAL_ALLOWANCE, INVESTOR_B, 5000);

        address[] memory feA = new address[](2);
        feA[0] = ENTITY_A;
        feA[1] = ENTITY_C;
        fr.setFindEntity(INVESTOR_A, feA);
        address[] memory feB = new address[](3);
        feB[0] = ENTITY_A;
        feB[1] = ENTITY_B;
        feB[2] = ENTITY_D;
        fr.setFindEntity(INVESTOR_B, feB);
        address[] memory feC = new address[](3);
        feC[0] = ENTITY_B;
        feC[1] = ENTITY_C;
        feC[2] = ENTITY_D;
        fr.setFindEntity(INVESTOR_C, feC);
    }

    /// Same attack, patched FiveFiftyRule: the transfer from InvestorA leaves the
    /// unrelated EntityB untouched, so the PoC's own "no corruption" check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FiveFiftyRule rule = e.rule();
        MiniToken marker = e.marker();

        vm.expectRevert(bytes("no corruption"));
        e.run();

        // Nothing was recorded as corrupted.
        assertEq(marker.balanceOf(SINK), 0, "no corrupted-allowance marker minted");
        assertEq(e.corruptionDelta(), 0, "no corruption delta");

        // The same transfer replayed directly on the patched rule (the revert above
        // rolled back the Exploit's configuration): unrelated entities keep their allowance.
        _build(rule);
        assertTrue(rule.canTransfer(INVESTOR_A, NEUTRAL, AMOUNT), "transfer allowed");
        assertEq(rule.getEntityAllowance(ENTITY_B), INITIAL_ALLOWANCE, "EntityB (unrelated) unchanged");
        assertEq(rule.getEntityAllowance(ENTITY_D), INITIAL_ALLOWANCE, "EntityD (unrelated) unchanged");
    }

    /// Sender path still works: the entities InvestorA belongs to are credited 2000 each
    /// (equity 5000 -> factor 2, amount 1000), both its own (EntityC) and the one whose
    /// catalyst is its co-group member InvestorB (EntityA).
    function test_patched_senderCreditsOwnEntities() public {
        FiveFiftyRule fr = new FiveFiftyRule();
        _build(fr);

        assertTrue(fr.canTransfer(INVESTOR_A, NEUTRAL, AMOUNT), "transfer allowed");
        assertEq(fr.getEntityAllowance(ENTITY_C), INITIAL_ALLOWANCE + 2000, "EntityC (A is catalyst) credited");
        assertEq(fr.getEntityAllowance(ENTITY_A), INITIAL_ALLOWANCE + 2000, "EntityA (A is member) credited");
        assertEq(fr.getEntityAllowance(ENTITY_B), INITIAL_ALLOWANCE, "EntityB untouched");
        assertEq(fr.getEntityAllowance(ENTITY_D), INITIAL_ALLOWANCE, "EntityD untouched");

        // An entity itself as sender is unchanged: its own allowance grows by `amount`.
        fr.setIndividual(ENTITY_B, true, 0, 0);
        assertTrue(fr.canTransfer(ENTITY_B, NEUTRAL, AMOUNT), "entity transfer allowed");
        assertEq(fr.getEntityAllowance(ENTITY_B), INITIAL_ALLOWANCE + AMOUNT, "entity sender credited");
    }

    /// Receiver path: an under-allowanced UNRELATED entity no longer blocks a transfer
    /// to InvestorA, but an under-allowanced entity InvestorA belongs to still does,
    /// and an allowed transfer debits exactly InvestorA's entities.
    function test_patched_receiverLimitStillEnforced() public {
        FiveFiftyRule fr = new FiveFiftyRule();
        _build(fr);

        // EntityB (unrelated to InvestorA) is starved: 1999 < 2000.
        fr.setEntity(ENTITY_B, 1999, INVESTOR_B, 5000);
        assertTrue(fr.canTransfer(NEUTRAL, INVESTOR_A, AMOUNT), "unrelated shortfall ignored");
        assertEq(fr.getEntityAllowance(ENTITY_A), INITIAL_ALLOWANCE - 2000, "EntityA debited");
        assertEq(fr.getEntityAllowance(ENTITY_C), INITIAL_ALLOWANCE - 2000, "EntityC debited");
        assertEq(fr.getEntityAllowance(ENTITY_B), 1999, "EntityB untouched");
        assertEq(fr.getEntityAllowance(ENTITY_D), INITIAL_ALLOWANCE, "EntityD untouched");

        // EntityA (InvestorA is a member, InvestorB its catalyst) is starved: still blocks.
        fr.setEntity(ENTITY_A, 1999, INVESTOR_B, 5000);
        assertFalse(fr.canTransfer(NEUTRAL, INVESTOR_A, AMOUNT), "own entity's limit still enforced");
    }
}
