// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OracleLess.fill first runs
// validateTarget(target), which requires the target to be on a whitelist curated by the
// deployer -- the target whitelist Oku added to fillOrder (AutomationMaster.validateTarget,
// gfx-labs/oku-custom-order-types@b449d79). The Exploit is unchanged.
import "../patch/src/test/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating.sol";

/// A legitimate swap target: fill() calls it, it does its work and records the call.
contract HonestRouter is IOracleTarget {
    uint256 public calls;

    function drain() external {
        calls++;
    }
}

// Patch verification for finding 44372 (OracleLess executes an attacker-controlled target).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating_exp.sol.
//
// Run offline: forge test --offline -vv
contract OracleLessPatchTest is Test {
    /// Same attack, patched OracleLess: fill() rejects the attacker's MaliciousTarget before
    /// calling it, so payout never runs and the contract keeps its 1000 funds.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();

        vm.expectRevert(bytes("Target !Valid"));
        exploit.run();

        // run() reverted as a whole: nothing was deployed or recorded by the attacker.
        assertEq(address(exploit.vault()), address(0), "no vault left behind");
        assertFalse(exploit.harmed(), "harm not recorded");

        // The same sequence step by step, without the all-or-nothing revert of run():
        OracleLess vault = new OracleLess();
        MaliciousTarget target = new MaliciousTarget(vault);
        vm.expectRevert(bytes("Target !Valid"));
        vault.fill(address(target));
        assertEq(vault.funds(), 1000, "vault keeps its funds");
        assertFalse(vault.safeTargets(address(target)), "malicious target not whitelisted");
    }

    /// An honest fill through a whitelisted target still works and leaves the funds alone;
    /// only the deployer can curate the list, and removing a target blocks it again.
    function test_patched_whitelistedTargetStillFills() public {
        OracleLess vault = new OracleLess();
        HonestRouter router = new HonestRouter();
        address[] memory targets = new address[](1);
        targets[0] = address(router);

        // An outsider cannot whitelist a target.
        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("!Allowed to set targets"));
        vault.whitelistTargets(targets);
        assertFalse(vault.safeTargets(address(router)), "outsider could not whitelist");

        // Before whitelisting, the router is rejected too.
        vm.expectRevert(bytes("Target !Valid"));
        vault.fill(address(router));

        // The deployer (targetSetter) whitelists it; fills go through.
        assertEq(vault.targetSetter(), address(this), "deployer is the target setter");
        vault.whitelistTargets(targets);
        assertTrue(vault.safeTargets(address(router)), "router whitelisted");

        vm.prank(address(0xA11CE));
        vault.fill(address(router));
        vault.fill(address(router));
        assertEq(router.calls(), 2, "router executed both fills");
        assertEq(vault.funds(), 1000, "funds untouched by honest fills");

        // whitelistTargets toggles, as in Oku's AutomationMaster: calling it again removes the target.
        vault.whitelistTargets(targets);
        assertFalse(vault.safeTargets(address(router)), "router removed");
        vm.expectRevert(bytes("Target !Valid"));
        vault.fill(address(router));
        assertEq(router.calls(), 2, "no call after removal");
    }
}
