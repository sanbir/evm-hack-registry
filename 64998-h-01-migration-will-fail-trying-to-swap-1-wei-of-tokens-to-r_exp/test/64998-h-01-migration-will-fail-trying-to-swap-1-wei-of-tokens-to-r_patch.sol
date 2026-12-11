// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): when the pool price is below the
// target, Migrator._adjustPoolPrice swaps sqrtPriceX96 - sqrtPriceX96Start (the gap to the
// target) instead of a hardcoded 1 wei, as Pashov H-01 recommends. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/64998-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r.sol";

// Patch verification for finding 64998 (g8keep migration swaps 1 wei and never reaches the
// target price). The control (migration reverts on the original code) is the PoC's own test,
// test/64998-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding64998PatchTest is Test {
    /// Same run, patched migrator: the swap reaches the 1000 target, migrate() succeeds, so the
    /// run's check that migration reverted fails. The same state then migrates in full.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken oldToken = e.oldToken();
        MiniToken newToken = e.newToken();
        MiniV3Pool pool = e.pool();
        address oldPool = address(e.oldPool());
        uint256 stuck = e.STUCK();

        vm.expectRevert(bytes("migration should revert"));
        e.run();

        // The same steps the run performs, without its check: 1,000,000 old tokens in the old
        // pool, then migrate(). On the original code this reverts with adjustFailed.
        oldToken.mint(oldPool, stuck);
        e.migrator().migrate();

        assertEq(pool.sqrtPriceX96(), 1000, "price reached the target");
        assertEq(oldToken.balanceOf(oldPool), 0, "nothing left in the old pool");
        assertEq(newToken.balanceOf(address(e)), stuck, "user received 1,000,000 new tokens");
        assertEq(oldToken.totalSupply(), 0, "old tokens burned");
        assertEq(newToken.totalSupply(), stuck, "new tokens minted 1:1");
        console2.log("patched: new tokens to user", newToken.balanceOf(address(e)));
        console2.log("patched: old pool balance", oldToken.balanceOf(oldPool));
        console2.log("patched: pool sqrt price", uint256(pool.sqrtPriceX96()));
    }

    /// An honest migration through the patched migrator, with a different user and balance:
    /// the swap of 900 (not a 1-wei nudge) lands exactly on the target and the balance converts
    /// 1:1. A second migration on the same pool, already at the target, also succeeds.
    function test_patched_migrationConvertsOldPoolBalance() public {
        address user = makeAddr("user");
        MiniToken oldToken = new MiniToken("OLD", "OLD");
        MiniToken newToken = new MiniToken("NEW", "NEW");
        MiniV3Pool pool = new MiniV3Pool(100);
        OldPool oldPool = new OldPool();
        Migrator m = new Migrator(address(pool), oldToken, newToken, address(oldPool), user);

        oldToken.mint(address(oldPool), 42_000 ether);
        m.migrate();
        assertEq(pool.sqrtPriceX96(), 1000, "target");
        assertEq(oldToken.balanceOf(address(oldPool)), 0, "old pool emptied");
        assertEq(newToken.balanceOf(user), 42_000 ether, "user got 42,000 new tokens");
        assertEq(m.tmpLPTokenId(), 1, "temporary liquidity still recorded");

        // A second migration on the same pool (already at the target) still succeeds.
        oldToken.mint(address(oldPool), 7 ether);
        m.migrate();
        assertEq(pool.sqrtPriceX96(), 1000, "target kept");
        assertEq(newToken.balanceOf(user), 42_007 ether, "second batch converted");
        assertEq(oldToken.balanceOf(address(oldPool)), 0, "old pool emptied again");
    }
}
