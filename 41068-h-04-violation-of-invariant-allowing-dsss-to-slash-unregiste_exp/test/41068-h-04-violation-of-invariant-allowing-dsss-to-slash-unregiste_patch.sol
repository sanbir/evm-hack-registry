// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched CoreLike: finalizeSlashing re-checks isOperatorRegisteredToDSS, the
// check Karak shipped for H-04. The Exploit and the rest of the file are unchanged.
import "../patch/src/test/41068-h-04-violation-of-invariant-allowing-dsss-to-slash-unregiste.sol";

// Patch verification for finding 41068 (Karak: a DSS finalizes a slash after the
// operator has unregistered). The control is the PoC's own test,
// test/41068-h-04-violation-of-invariant-allowing-dsss-to-slash-unregiste_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Karak41068PatchTest is Test {
    function setUp() public {
        // Same timestamp as the Playground block and the original PoC, so the
        // backdated request times do not underflow.
        vm.warp(0x65b0a380);
    }

    /// Same attack, patched Core. run() reverts inside finalizeSlashing. Replaying
    /// the same calls as separate transactions leaves the operator unregistered
    /// and the queued slash unfinalized.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        CoreLike core = exploit.core();
        address operator = exploit.operator();
        address dss = exploit.dss();

        vm.expectRevert(bytes("not registered"));
        exploit.run();

        assertEq(core.slashedCount(operator), 0, "run() left no slash");
        assertEq(core.nextSlashId(), 1, "run() left no slash request");

        core.registerAndStake(operator, dss);
        uint256 stakeUpdateId = core.requestUpdateVaultStakeInDSS(operator, dss, 9 days);
        uint256 slashId = core.requestSlashing(dss, operator, 2 days);
        core.finalizeUpdateVaultStakeInDSS(stakeUpdateId);
        core.unregisterOperatorFromDSS(operator, dss);

        assertFalse(core.isOperatorRegisteredToDSS(operator, dss), "unregistered");
        assertFalse(core.isVaultStakedInDSS(operator, dss), "unstaked");

        vm.expectRevert(bytes("not registered"));
        core.finalizeSlashing(slashId);

        assertEq(core.slashedCount(operator), 0, "unregistered operator was not slashed");
        (,,, bool finalized) = core.slashRequests(slashId);
        assertFalse(finalized, "slash stays unfinalized");
    }

    /// A registered operator is still slashed once the veto window has passed.
    /// An earlier request inside the window still reverts, and does not count.
    function test_patched_registeredOperatorStillSlashable() public {
        CoreLike core = new CoreLike();
        address operator = address(new Operator());
        address dss = address(new DSS());

        core.registerAndStake(operator, dss);

        uint256 early = core.requestSlashing(dss, operator, 0);
        vm.expectRevert(bytes("veto window active"));
        core.finalizeSlashing(early);

        uint256 slashId = core.requestSlashing(dss, operator, 2 days);
        core.finalizeSlashing(slashId);

        assertTrue(core.isOperatorRegisteredToDSS(operator, dss), "still registered");
        assertEq(core.slashedCount(operator), 1, "one finalized slash");
        (,,, bool earlyFinalized) = core.slashRequests(early);
        assertFalse(earlyFinalized, "immature slash not finalized");
        (,,, bool finalized) = core.slashRequests(slashId);
        assertTrue(finalized, "mature slash finalized");
    }

    /// Unregister is unchanged: with no slash pending, unstake then unregister
    /// still clears registration, and a later slash request is rejected.
    function test_patched_unregisterWithoutSlashStillWorks() public {
        CoreLike core = new CoreLike();
        address operator = address(new Operator());
        address dss = address(new DSS());

        core.registerAndStake(operator, dss);
        uint256 stakeUpdateId = core.requestUpdateVaultStakeInDSS(operator, dss, 9 days);
        core.finalizeUpdateVaultStakeInDSS(stakeUpdateId);
        core.unregisterOperatorFromDSS(operator, dss);

        assertFalse(core.isVaultStakedInDSS(operator, dss), "unstaked");
        assertFalse(core.isOperatorRegisteredToDSS(operator, dss), "unregistered");
        assertEq(core.slashedCount(operator), 0, "never slashed");

        vm.expectRevert(bytes("not registered"));
        core.requestSlashing(dss, operator, 0);
    }
}
