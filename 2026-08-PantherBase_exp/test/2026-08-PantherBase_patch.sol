// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RealityModule is disabled
// unless governance (its avatar, the Safe) switches it on for an active proposal, and
// executeProposal refuses to run while it is disabled. This is the "disable the
// Reality module when there is no active governance proposal" safeguard Panther had
// on its other deployments but not on Base. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {Exploit, RealityModule, Safe, ZKP} from "../patch/src/test/2026-08-PantherBase.sol";

// Patch verification for the Panther Protocol (Base) Reality-module capture.
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/2026-08-PantherBase_exp.sol.
//
// Run offline: cd 2026-08-PantherBase_exp && forge test --offline -vv
contract PantherBasePatchTest is Test {
    uint256 internal constant ZKP_AMOUNT = 5120000e18;

    /// Same attack, patched module: propose and self-answer still go through, but the
    /// module is disabled (no active governance proposal), so executeProposal reverts
    /// and the Safe keeps all of its ZKP.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ZKP zkp = e.zkp();
        Safe safe = e.safe();
        RealityModule module = e.module();
        assertFalse(module.enabled(), "setup: module idle");
        assertEq(zkp.balanceOf(address(safe)), ZKP_AMOUNT, "setup: Safe funded");

        vm.expectRevert(bytes("module disabled"));
        e.run();

        assertEq(zkp.balanceOf(address(safe)), ZKP_AMOUNT, "Safe keeps all ZKP");
        assertEq(zkp.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.profit(), 0, "no profit recorded");
        emit log_named_decimal_uint("Safe ZKP after blocked attack", zkp.balanceOf(address(safe)), 18);
    }

    /// The attacker cannot switch the module on itself: only the avatar can.
    function test_patched_onlyAvatarCanEnable() public {
        Exploit e = new Exploit();
        RealityModule module = e.module();
        vm.expectRevert(bytes("only avatar"));
        module.setEnabled(true);
        assertFalse(module.enabled(), "still disabled");
    }

    /// Governance still works: while governance has the module switched on for an
    /// active proposal, a finalized "yes" executes the proposal's call on the Safe;
    /// switched off again, nothing executes.
    function test_patched_activeProposalStillExecutes() public {
        Exploit e = new Exploit();
        ZKP zkp = e.zkp();
        Safe safe = e.safe();
        RealityModule module = e.module();
        address grantee = address(0xBEEF);
        uint256 grant = 1000e18;

        // The Safe's owners open a governance window (modelled as a call from the Safe).
        vm.prank(address(safe));
        module.setEnabled(true);

        uint256 id = module.ask();
        module.answerYesWithBond(id);
        bytes memory data = abi.encodeWithSelector(zkp.transfer.selector, grantee, grant);

        // Before the 12h timeout the answer is not final.
        vm.expectRevert(bytes("not finalized"));
        module.executeProposal(id, address(zkp), data);

        module.setNow(block.timestamp + 43201);
        module.executeProposal(id, address(zkp), data);
        assertEq(zkp.balanceOf(grantee), grant, "grant paid");
        assertEq(zkp.balanceOf(address(safe)), ZKP_AMOUNT - grant, "Safe debited once");

        // Window closed: a second finalized proposal cannot execute.
        vm.prank(address(safe));
        module.setEnabled(false);
        uint256 id2 = module.ask();
        module.answerYesWithBond(id2);
        module.setNow(block.timestamp + 2 * 43201);
        vm.expectRevert(bytes("module disabled"));
        module.executeProposal(id2, address(zkp), data);
        assertEq(zkp.balanceOf(grantee), grant, "no second payment");
    }
}
