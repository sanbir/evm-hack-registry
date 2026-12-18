// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy: setPendingAdmin requires msg.sender == admin, the check Origin
// shipped for TOB-OUSD-009. admin is a fixed address, not the deployer. run() calls
// setPendingAdmin internally, so msg.sender stays whoever called run().
import "../patch/src/test/18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori.sol";

// Patch verification for finding 18200 (a regular proposal can take over Timelock.admin).
// The control (the takeover succeeds on the original code) is the PoC's own test,
// test/18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori_exp.sol.
//
// Run: _shared/run_poc.sh 18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori_exp -vv
contract PoC_18200_Patch is Test {
    address internal constant ADMIN = 0x000000000000000000000000000000000000a11c;
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same proposal, patched timelock: the caller of run() is not the fixed admin, so
    /// onlyAdmin reverts. pendingAdmin stays unset and the proposal does not execute.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.admin(), ADMIN, "admin is the fixed address");
        assertEq(e.pendingAdmin(), address(0), "no pending admin");
        assertFalse(e.proposalExecuted(), "no proposal yet");

        vm.expectRevert(bytes("Caller is not the admin"));
        e.run();
        assertEq(e.pendingAdmin(), address(0), "pending admin unchanged");
        assertFalse(e.proposalExecuted(), "proposal rolled back");

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("Caller is not the admin"));
        e.run();
        assertEq(e.pendingAdmin(), address(0), "pending admin unchanged after attacker");
        assertFalse(e.proposalExecuted(), "proposal rolled back after attacker");
        console2.log("pendingAdmin after reverted proposal", e.pendingAdmin());
    }

    /// The fixed admin can still rotate pendingAdmin. Anyone else cannot.
    function test_patched_adminCanSetPendingAdmin() public {
        Exploit e = new Exploit();
        address next = address(0xA11CE);

        vm.prank(ADMIN);
        e.setPendingAdmin(next);
        assertEq(e.pendingAdmin(), next, "admin set pending admin");
        assertFalse(e.proposalExecuted(), "direct admin call is not a proposal");
        console2.log("pendingAdmin set by admin", e.pendingAdmin());

        vm.prank(address(0xB0B));
        vm.expectRevert(bytes("Caller is not the admin"));
        e.setPendingAdmin(address(0xB0B));
        assertEq(e.pendingAdmin(), next, "non-admin cannot set it");
    }
}
