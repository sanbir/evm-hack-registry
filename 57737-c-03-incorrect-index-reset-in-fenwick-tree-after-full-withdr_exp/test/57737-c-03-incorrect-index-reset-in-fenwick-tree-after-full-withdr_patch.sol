// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FenwickPool.fullWithdraw() always
// zeroes fenwicksTree[1..MAX], the reset Pashov's C-03 recommends. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/57737-c-03-incorrect-index-reset-in-fenwick-tree-after-full-withdr.sol";

// Patch verification for finding 57737 (stale Fenwick index after a full withdrawal).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57737-c-03-incorrect-index-reset-in-fenwick-tree-after-full-withdr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57737PatchTest is Test {
    /// Same attack, patched pool: the full withdrawal clears index 3, so the exploit's check that
    /// the stale 100 survived reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        FenwickPool pool = e.pool();
        Holder victim = e.victim();
        assertEq(pool.resetAll(), false, "setup: the exploit's pool has resetAll = false");

        vm.expectRevert(bytes("index 3 survived the withdrawal"));
        e.run();

        // Nothing moved: the other LP still holds its 100 and the pool holds nothing extra.
        assertEq(token.balanceOf(address(victim)), 100 ether, "other LP keeps 100");
        assertEq(token.balanceOf(address(pool)), 0, "pool holds no tokens");
        assertEq(token.balanceOf(address(e)), 450 ether, "exploit holds only its minted 450");
        assertEq(e.taken(), 0, "nothing removed");
        assertEq(e.unlocked(), 0, "no inflated prefix recorded");
    }

    /// The same two-epoch sequence done by hand on the patched pool (resetAll = false): the first
    /// epoch pays 300, every node is cleared, the second epoch unlocks exactly its 150 and the other
    /// LP's 100 stays in the pool.
    function test_patched_fullWithdrawClearsTreeAndNewEpochPaysOnlyItsDeposits() public {
        Asset token = new Asset();
        FenwickPool pool = new FenwickPool(token, false);
        Holder victim = new Holder();
        token.mint(address(this), 450 ether);
        token.mint(address(victim), 100 ether);
        token.approve(address(pool), type(uint256).max);
        victim.approve(token, address(pool), 100 ether);

        pool.deposit(1, 100 ether);
        pool.deposit(2, 100 ether);
        pool.deposit(3, 100 ether);
        assertEq(pool.prefix(3), 300 ether, "first epoch unlocks 300");
        assertEq(pool.fullWithdraw(), 300 ether, "full withdraw pays 300");
        for (uint256 i = 1; i <= 8; i++) {
            assertEq(pool.fenwicksTree(i), 0, "every node cleared");
        }

        victim.fund(pool, 100 ether);
        pool.deposit(1, 50 ether);
        assertEq(pool.fenwicksTree(3), 0, "index 3 is empty after the dirty deposit");
        pool.deposit(2, 50 ether);
        pool.deposit(3, 50 ether);
        assertEq(pool.prefix(1), 50 ether, "prefix(1)");
        assertEq(pool.prefix(2), 100 ether, "prefix(2)");
        assertEq(pool.prefix(3), 150 ether, "prefix(3) is the 150 deposited");
        assertEq(pool.removeLiquidity(3), 150 ether, "remove pays 150");
        assertEq(token.balanceOf(address(pool)), 100 ether, "other LP keeps 100");
        assertEq(token.balanceOf(address(this)), 450 ether, "depositor is whole, no gain");
    }

    /// Nodes off the 1-2-4-8 chain (5, 6, 7) are cleared too, and deposits within one epoch still
    /// accumulate normally.
    function test_patched_offChainNodesClearedAndDepositsAccumulate() public {
        Asset token = new Asset();
        FenwickPool pool = new FenwickPool(token, false);
        token.mint(address(this), 1_000 ether);
        token.approve(address(pool), type(uint256).max);

        pool.deposit(5, 10 ether);
        pool.deposit(6, 20 ether);
        pool.deposit(7, 30 ether);
        assertEq(pool.prefix(7), 60 ether, "prefix(7)");
        assertGt(pool.fenwicksTree(5) + pool.fenwicksTree(6) + pool.fenwicksTree(7), 0, "off-chain nodes used");
        assertEq(pool.fullWithdraw(), 60 ether, "full withdraw pays 60");
        assertEq(pool.fenwicksTree(5), 0, "node 5 cleared");
        assertEq(pool.fenwicksTree(6), 0, "node 6 cleared");
        assertEq(pool.fenwicksTree(7), 0, "node 7 cleared");

        pool.deposit(4, 5 ether);
        pool.deposit(7, 1 ether);
        pool.deposit(7, 2 ether);
        assertEq(pool.prefix(6), 5 ether, "prefix(6) after new epoch");
        assertEq(pool.prefix(7), 8 ether, "prefix(7) after new epoch");
        assertEq(pool.prefix(8), 8 ether, "prefix(8) after new epoch");
    }
}
