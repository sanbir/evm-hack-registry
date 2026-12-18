// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GnosisSafeRegistry's register path
// now requires getModules() == address(0) before it stores a safe under owners[0], the
// "no modules attached" restriction OpenZeppelin recommended and Augur enforced in commit
// 7787dba1. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/11479-c01-anyone-can-register-backdoored-wallets-for-any-owner-in.sol";

// Patch verification for finding 11479 (anyone can register backdoored wallets for any owner).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/11479-c01-anyone-can-register-backdoored-wallets-for-any-owner-in_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding11479PatchTest is Test {
    /// Same attack, patched registry: the stranger's module-enabled safe cannot be registered
    /// under the victim, so the victim never approves it and keeps all 2,000 CASH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Cash cash = e.cash();
        GnosisSafeRegistry registry = e.registry();
        address victim = address(e.victim());
        address module = address(e.module());
        assertEq(cash.balanceOf(victim), 2 * e.N(), "setup: victim holds 2,000 CASH");

        // register() reverts "Safe has a module"; the safe's execTransactionFromModule turns the
        // failed call into "module call failed", which unwinds the whole run().
        vm.expectRevert(bytes("module call failed"));
        e.run();

        assertEq(address(registry.getSafe(victim)), address(0), "nothing registered under the victim");
        assertEq(cash.balanceOf(victim), 2 * e.N(), "victim keeps 2,000 CASH");
        assertEq(cash.balanceOf(module), 0, "module got nothing");
        console2.log("victim CASH after patched run");
        console2.log(cash.balanceOf(victim));
        console2.log("module CASH after patched run");
        console2.log(cash.balanceOf(module));
    }

    /// The registry's own revert reason: a proxy that passes every original check (code hash,
    /// master copy, threshold 1, one owner = victim) but has a module is refused.
    function test_patched_registryRejectsSafeWithModule() public {
        Exploit e = new Exploit();
        GnosisSafeRegistry registry = e.registry();
        address victim = address(e.victim());
        Proxy backdoor = new Proxy(address(e.master()));
        ISafeExec(address(backdoor)).setup(victim, address(e.module()));
        assertEq(keccak256(address(backdoor).code), registry.proxyCodeHash(), "code hash matches");

        vm.prank(address(backdoor));
        vm.expectRevert(bytes("Safe has a module"));
        registry.register();
        assertEq(address(registry.getSafe(victim)), address(0), "not registered");
    }

    /// Honest flow still works: the victim's own module-free safe registers through the owner's
    /// execTransaction, getSafe returns it, the victim approves it, and the stranger's module
    /// cannot spend through it.
    function test_patched_ownerRegistersModuleFreeSafe() public {
        Exploit e = new Exploit();
        Cash cash = e.cash();
        GnosisSafeRegistry registry = e.registry();
        Victim victim = e.victim();
        BackdoorModule module = e.module();

        Proxy clean = new Proxy(address(e.master()));
        ISafeExec(address(clean)).setup(address(victim), address(0));
        victim.registerOwn(address(clean), address(registry));
        assertEq(address(registry.getSafe(address(victim))), address(clean), "clean safe is current");
        assertEq(address(registry.accountSafes(address(victim), 0)), address(clean), "stored at index 0");

        victim.approveRegistered(address(registry), address(cash), e.N());
        assertEq(cash.allowance(address(victim), address(clean)), e.N(), "victim approved its safe");
        assertFalse(
            module.trySpend(address(clean), address(cash), address(victim), address(module), e.N()),
            "module cannot spend"
        );
        assertEq(cash.balanceOf(address(victim)), 2 * e.N(), "victim keeps 2,000 CASH");
        assertEq(cash.allowance(address(victim), address(clean)), e.N(), "allowance unused");
    }
}
