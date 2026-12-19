// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): rebalanceOrderPostHook
// unlocks first, and sync plus the transfer run in unlockCallback while the lock
// is open — the fix Bunni shipped in commit a8497a9. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/43546-h-01-function-poolmanagersync-called-before-the-unlock-proce.sol";

// Patch verification for finding 43546 (poolManager.sync before unlock).
// The control (the post-hook reverts and 60 stays on the hook) is the PoC's own
// test, test/43546-h-01-function-poolmanagersync-called-before-the-unlock-proce_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43546PatchTest is Test {
    /// Same attack, patched hook: the post-hook succeeds, so run() reverts on its
    /// success-path check. Replaying the same mint / setOutput / post-hook calls
    /// shows the 60 output reaches the pool instead of sticking on the hook.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("rebalanced"));
        e.run();

        // run() reverted, so the mint never stayed on the hook.
        assertEq(e.token().balanceOf(address(e.hook())), 0, "run reverted, hook empty");
        assertEq(e.token().balanceOf(address(e.poolManager())), 0, "run reverted, pool empty");
        assertFalse(e.hook().rebalanced(), "run reverted, flag unset");

        // Same calls the exploit makes, without the PoC's expected-revert check.
        Exploit settled = new Exploit();
        settled.token().mint(address(settled.hook()), 60 ether);
        settled.hook().setOutput(60 ether);
        settled.hook().rebalanceOrderPostHook();

        assertTrue(settled.hook().rebalanced(), "rebalanced");
        assertEq(settled.poolManager().syncedCurrency(), address(settled.token()), "synced");
        assertEq(settled.token().balanceOf(address(settled.hook())), 0, "hook cleared");
        assertEq(settled.token().balanceOf(address(settled.poolManager())), 60 ether, "pool received output");
    }

    /// Honest caller: the post-hook still settles a recorded output amount into
    /// the pool manager while the lock is open.
    function test_patched_postHookSettlesOutput() public {
        ERC20 token = new ERC20("USDC", 18);
        PoolManager poolManager = new PoolManager();
        BunniHook hook = new BunniHook(poolManager, token);

        token.mint(address(hook), 60 ether);
        hook.setOutput(60 ether);
        hook.rebalanceOrderPostHook();

        assertTrue(hook.rebalanced(), "flag");
        assertEq(poolManager.syncedCurrency(), address(token), "currency synced");
        assertEq(poolManager.syncedBalance(), 0, "sync snapshots the pre-transfer balance");
        assertEq(token.balanceOf(address(hook)), 0, "hook paid out");
        assertEq(token.balanceOf(address(poolManager)), 60 ether, "pool holds the output");
        assertFalse(poolManager.unlocked(), "lock closed after the callback");
    }
}
