// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): G8Token.buy() refuses the
// Uniswap V3 pool as recipient until the token has migrated, the same guard transfer()
// already has (Pashov's recommendation for H-03). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {Exploit, WETH, G8Token, UniV3Pool} from
    "../patch/src/test/45308-h-03-its-possible-to-add-liquidity-to-uniswapv3-while-token.sol";

// Patch verification for finding 45308 (buy() funds the Uniswap V3 pool before migration).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45308-h-03-its-possible-to-add-liquidity-to-uniswapv3-while-token_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45308PatchTest is Test {
    address constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched token: the mint callback's buy(pool) reverts, so mint() cannot
    /// be paid, no pre-migration LP exists, no WETH is taken and migration still works.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        G8Token token = e.token();
        UniV3Pool pool = e.pool();
        WETH weth = e.weth();

        vm.expectRevert(bytes("no pool buy"));
        e.run();

        // No liquidity was added and nothing was taken.
        assertEq(pool.totalLiq(), 0, "no pre-migration LP");
        assertFalse(pool.initialized(), "pool not seeded");
        assertEq(token.balanceOf(address(pool)), 0, "pool holds no G8");
        assertEq(weth.balanceOf(address(pool)), 0, "pool holds no WETH");
        assertEq(weth.balanceOf(SINK), 0, "sink got no WETH");
        assertEq(weth.balanceOf(address(e.victim())), 0, "victim was never charged (funding rolled back)");

        // Migration is not bricked: the pool is empty, so migrate() succeeds.
        token.migrate(address(pool));
        assertTrue(token.migrated(), "migrated");
    }

    /// Honest buys still work: any non-pool recipient is credited, the pool is refused only
    /// before migration, and after migration buy(pool) and transfer(pool) both go through.
    function test_patched_buyStillWorks() public {
        Exploit e = new Exploit();
        G8Token token = e.token();
        address pool = address(e.pool());
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        token.buy(alice, 5e17);
        assertEq(token.balanceOf(alice), 5e17, "alice credited");
        assertEq(token.totalSupply(), 5e17, "supply grows");

        vm.prank(alice);
        token.transfer(bob, 2e17);
        assertEq(token.balanceOf(bob), 2e17, "transfer between users works");

        vm.expectRevert(bytes("no pool buy"));
        token.buy(pool, 1);

        token.migrate(pool);
        token.buy(pool, 1e15);
        assertEq(token.balanceOf(pool), 1e15, "pool can be credited after migration");
        vm.prank(alice);
        token.transfer(pool, 1e17);
        assertEq(token.balanceOf(pool), 1e15 + 1e17, "transfer to pool after migration");
        assertEq(token.totalSupply(), 5e17 + 1e15, "supply");
    }
}
