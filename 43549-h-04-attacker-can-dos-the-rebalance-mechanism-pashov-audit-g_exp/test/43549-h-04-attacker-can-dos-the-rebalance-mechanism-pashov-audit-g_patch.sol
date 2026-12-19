// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): rebalanceOrderPreHook
// caches the token balance before the pull and requires the increase to be at
// least the order amount, the check Bunni shipped in PR #98. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/43549-h-04-attacker-can-dos-the-rebalance-mechanism-pashov-audit-g.sol";

// Patch verification for finding 43549 (a 1 wei donation DoS of rebalanceOrderPreHook).
// The control (the donation bricks the rebalance on the original code) is the PoC's
// own test, test/43549-h-04-attacker-can-dos-the-rebalance-mechanism-pashov-audit-g_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43549PatchTest is Test {
    /// Same attack, patched hook: the leftover wei no longer fails the check, so
    /// the prehook succeeds and the exploit's require(dos, "rebalanced") reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BunniHook hook = e.hook();
        Token token = e.token();

        vm.expectRevert(bytes("rebalanced"));
        e.run();

        // The run was rolled back: the donation never stuck, the flag is still false.
        assertFalse(hook.rebalanced(), "run rolled back");
        assertEq(token.balanceOf(address(hook)), 0, "donation rolled back");
        assertFalse(e.dos(), "dos flag not stored");

        // The same leftover that used to brick the hook no longer does.
        token.mint(address(this), 1000e18 + 1);
        token.transfer(address(hook), 1);
        hook.rebalanceOrderPreHook(1000e18);
        assertTrue(hook.rebalanced(), "rebalance completed with leftover wei");
        assertEq(token.balanceOf(address(hook)), 1000e18 + 1, "pull plus donation");
    }

    /// An honest pull onto an empty hook still succeeds, and a leftover balance
    /// larger than 1 wei still lets the rebalance complete.
    function test_patched_rebalanceStillWorks() public {
        Token t = new Token();
        BunniHook h = new BunniHook(t);
        t.mint(address(this), 1000e18);
        h.rebalanceOrderPreHook(1000e18);
        assertTrue(h.rebalanced(), "empty hook rebalances");
        assertEq(t.balanceOf(address(h)), 1000e18, "exact pull");

        Token t2 = new Token();
        BunniHook h2 = new BunniHook(t2);
        t2.mint(address(this), 1000e18 + 123);
        t2.transfer(address(h2), 123);
        h2.rebalanceOrderPreHook(1000e18);
        assertTrue(h2.rebalanced(), "leftover 123 wei still rebalances");
        assertEq(t2.balanceOf(address(h2)), 1000e18 + 123, "pull plus leftover");
    }
}
