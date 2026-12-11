// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Migrator._adjustPoolPrice swaps
// sqrtPriceX96 - sqrtPriceX96Start instead of a hardcoded 1 wei when it has to push the price
// up, as Pashov's H-01 recommends. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/45306-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r.sol";

// Patch verification for finding 45306 (g8keep migration swaps 1 wei and never reaches the
// target price). The control (migration fails on the original code) is the PoC's own test,
// test/45306-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45306PatchTest is Test {
    /// Same run, patched migrator: the swap reaches the target price 5000, migrate moves the
    /// 1000 tokens into the pool, and the run's check that adjustment failed reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MigToken token = e.token();
        UniPool pool = e.pool();
        Migrator migrator = e.migrator();

        vm.expectRevert(bytes("price not reached"));
        e.run();

        // The same steps without the run's final checks: the migration completes.
        token.mint(address(this), 1000 ether);
        token.transfer(address(migrator), 1000 ether);
        migrator.migrate();

        assertFalse(migrator.adjustFailed(), "adjust ok");
        assertTrue(migrator.migrated(), "migrated");
        assertEq(pool.price(), 5000, "target price reached");
        assertEq(token.balanceOf(address(migrator)), 0, "nothing left on the migrator");
        assertEq(token.balanceOf(address(pool)), 1000 ether, "pool holds the 1000 tokens");
        console2.log("patched pool price", uint256(pool.price()));
        console2.log("pool token balance", token.balanceOf(address(pool)));
    }

    /// Migration works from any starting price: far below the target, one step below it,
    /// and above it (the unchanged downward branch). Deposits go in through deposit().
    function test_patched_migratesFromAnyStartPrice() public {
        _migrateFrom(1000);
        _migrateFrom(4999);
        _migrateFrom(6000);
    }

    function _migrateFrom(uint160 start) internal {
        MigToken token = new MigToken();
        UniPool pool = new UniPool(start);
        Migrator migrator = new Migrator(token, pool);
        token.mint(address(this), 250 ether);
        migrator.deposit(250 ether);
        assertEq(token.balanceOf(address(migrator)), 250 ether, "deposited");

        migrator.migrate();

        assertFalse(migrator.adjustFailed(), "adjust ok");
        assertTrue(migrator.migrated(), "migrated");
        assertEq(pool.price(), migrator.TARGET_PRICE(), "at target");
        assertEq(token.balanceOf(address(pool)), 250 ether, "pool holds the deposit");
        assertEq(token.balanceOf(address(migrator)), 0, "migrator empty");
        assertEq(migrator.lastTmpLp(), 1, "temporary liquidity still added");
    }
}
