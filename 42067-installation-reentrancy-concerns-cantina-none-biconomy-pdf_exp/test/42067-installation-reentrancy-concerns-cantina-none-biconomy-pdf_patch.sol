// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SmartSessions.enableSessions
// installs policies before the session and its validator, the order Rhinestone
// shipped in PR 102. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/42067-installation-reentrancy-concerns-cantina-none-biconomy-pdf.sol";

// Patch verification for finding 42067 (installation reentrancy in enableSessions).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42067-installation-reentrancy-concerns-cantina-none-biconomy-pdf_exp.sol.
//
// Run offline: forge test --offline -vv
contract QuietPolicy is IPolicy {
    function initializeWithMultiplexer(address, bytes32, bytes calldata) external {}
}

contract Finding42067PatchTest is Test {
    /// Same attack, patched SmartSessions: the policy callback runs while the
    /// session is still unset, isValidSignature returns FAIL, and installExecutor
    /// reverts with erc1271. The mint inside run() is rolled back with the revert.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("erc1271"));
        e.run();

        assertEq(e.usd().balanceOf(address(e)), 0, "module received nothing");
        assertEq(e.usd().balanceOf(address(e.account())), 0, "mint rolled back with the revert");
        assertEq(e.account().moduleCount(), 1, "no second module");
        assertEq(e.account().executor(), address(0), "executor unset");
        assertFalse(e.sessions().sessionEnabled(address(e.account())), "session not enabled");
        assertFalse(e.sessions().erc1271Installed(address(e.account())), "policies not left half-written");
    }

    /// Honest enable still works: a policy that does not call out can be installed,
    /// the session and validator are stored, and the account keeps its 1000 USD.
    function test_patched_honestEnableInstallsSession() public {
        Usd usd = new Usd();
        QuietPolicy policy = new QuietPolicy();
        YesValidator validator = new YesValidator();
        SmartSessions sessions = new SmartSessions();
        SmartAccount account = new SmartAccount(ISmartSessions(address(sessions)), usd, validator);
        usd.mint(address(account), 1000 ether);

        account.enableLimitedSession(address(policy), "");

        assertTrue(sessions.sessionEnabled(address(account)), "session enabled");
        assertEq(sessions.validatorOf(address(account)), address(validator), "validator stored");
        assertTrue(sessions.erc1271Installed(address(account)), "erc1271 policy installed");
        assertTrue(sessions.actionPolicySet(address(account)), "action policy installed");
        assertEq(usd.balanceOf(address(account)), 1000 ether, "account keeps 1000");
        assertEq(account.moduleCount(), 1, "no second module");
        assertEq(account.executor(), address(0), "executor unset");

        vm.prank(address(account));
        assertEq(
            sessions.isValidSignature(keccak256("smart-sessions-drain"), ""),
            sessions.FAIL(),
            "installed erc1271 policy rejects the drain hash"
        );

        vm.expectRevert(bytes("erc1271"));
        account.installExecutor(address(this), address(usd), 1000 ether, keccak256("smart-sessions-drain"));
        assertEq(usd.balanceOf(address(account)), 1000 ether, "1000 stayed after the rejected install");
        assertEq(account.moduleCount(), 1, "moduleCount unchanged");
    }
}
