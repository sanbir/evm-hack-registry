// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NexusAccount._fallback
// calls _checkRegistry(handler, MODULE_TYPE_FALLBACK) before handler.call, the
// check Spearbit recommended. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/43812-erc-7484-registry-checks-missing-on-calls-to-modules-spearbi.sol";

// Patch verification for finding 43812 (fallback skips the ERC-7484 registry).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43812-erc-7484-registry-checks-missing-on-calls-to-modules-spearbi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43812PatchTest is Test {
    /// Same attack, patched account: the fallback re-checks the registry, the
    /// revoked handler is rejected, and the 1000 tokens stay on the account.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("unregistered module call failed"));
        e.run();

        assertEq(e.token().balanceOf(address(e.handler())), 0, "module received nothing");
        assertEq(e.token().balanceOf(address(e.account())), 1000 ether, "account keeps 1000");
        // run() reverts as a whole, so the revoke inside it is rolled back too.
        assertTrue(e.registry().attested(address(e.handler())), "revoke rolled back with run()");
        emit log_named_uint("patched_module_balance", e.token().balanceOf(address(e.handler())));
        emit log_named_uint("patched_account_balance", e.token().balanceOf(address(e.account())));
    }

    /// An attested fallback handler still serves a sweep: the registry check
    /// passes, the handler runs, and the account pays the 1000 tokens.
    function test_patched_attestedHandlerStillSweeps() public {
        MockToken token = new MockToken();
        ERC7484Registry registry = new ERC7484Registry();
        DrainHandler handler = new DrainHandler();
        NexusAccount account = new NexusAccount(registry, token, address(handler));
        registry.attest(address(handler));
        token.mint(address(account), 1000 ether);

        (bool ok,) = address(account).call(
            abi.encodeWithSelector(DrainHandler.sweep.selector, address(token), 1000 ether)
        );
        assertTrue(ok, "attested sweep failed");
        assertEq(token.balanceOf(address(handler)), 1000 ether, "handler received 1000");
        assertEq(token.balanceOf(address(account)), 0, "account paid 1000");
        emit log_named_uint("honest_module_balance", token.balanceOf(address(handler)));
        emit log_named_uint("honest_account_balance", token.balanceOf(address(account)));
    }
}
