// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): EntangleTestBridge.withdraw
// takes a reentrancy lock and decrements tokenStorage before token.transfer.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the attack it runs.
import "../patch/src/test/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto.sol";

// Patch verification for finding 51374 (withdraw updates liquidity after the token callback).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding51374PatchTest is Test {
    /// Same attack, patched bridge: the callback's nested withdraw hits the lock,
    /// the receiver is paid once, and run()'s triple-drain check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        HookToken token = e.token();
        EntangleTestBridge bridge = e.bridge();
        ReentrantReceiver attacker = e.attacker();

        assertEq(token.balanceOf(address(bridge)), 300, "setup: bridge holds 300");
        assertEq(bridge.tokenStorage(address(token)), 300, "setup: liquidity 300");
        assertEq(token.balanceOf(address(attacker)), 0, "setup: receiver empty");

        vm.expectRevert(bytes("triple drain failed"));
        e.run();

        // run() reverted, so the single 100-token payout inside it was rolled back.
        assertEq(token.balanceOf(address(attacker)), 0, "receiver still empty after revert");
        assertEq(token.balanceOf(address(bridge)), 300, "bridge still holds 300");
        assertEq(bridge.tokenStorage(address(token)), 300, "liquidity still 300");

        // The same attack path, without the exploit's require, pays 100 once.
        attacker.attack();
        assertEq(token.balanceOf(address(attacker)), 100, "receiver paid 100 once");
        assertEq(token.balanceOf(address(bridge)), 200, "bridge keeps 200");
        assertEq(bridge.tokenStorage(address(token)), 200, "liquidity decremented once");
        // Nested withdraw reverts, so tokensReceived rolls back callbacks++.
        assertEq(attacker.callbacks(), 0, "nested withdraw reverted");
    }

    /// An honest caller can still withdraw, a second withdrawal still works, and
    /// a request above remaining liquidity still reverts.
    function test_patched_withdrawPaysCallerAndUpdatesLiquidity() public {
        HookToken token = new HookToken();
        EntangleTestBridge bridge = new EntangleTestBridge();
        token.mint(address(bridge), 300);
        bridge.seed(token, 300);

        bridge.withdraw(token, 100);
        assertEq(token.balanceOf(address(this)), 100, "first withdraw pays 100");
        assertEq(token.balanceOf(address(bridge)), 200, "bridge keeps 200");
        assertEq(bridge.tokenStorage(address(token)), 200, "liquidity 200");

        bridge.withdraw(token, 50);
        assertEq(token.balanceOf(address(this)), 150, "second withdraw pays 50");
        assertEq(bridge.tokenStorage(address(token)), 150, "liquidity 150");

        vm.expectRevert(bytes("liquidity"));
        bridge.withdraw(token, 151);
        assertEq(token.balanceOf(address(bridge)), 150, "over-withdraw leaves bridge balance");
        assertEq(bridge.tokenStorage(address(token)), 150, "over-withdraw leaves liquidity");
    }
}
