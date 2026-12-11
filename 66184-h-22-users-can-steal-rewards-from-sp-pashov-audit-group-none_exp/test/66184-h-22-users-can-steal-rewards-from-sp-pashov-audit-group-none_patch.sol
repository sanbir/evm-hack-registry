// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StablePool keeps a
// reward-per-deToken index and records the index each user was last paid at, so a
// withdraw pays only the RAAC that accrued since that user's previous claim.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/66184-h-22-users-can-steal-rewards-from-sp-pashov-audit-group-none.sol";

// Patch verification for finding 66184 (Pashov, Regnum Aurum H-22).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66184-h-22-users-can-steal-rewards-from-sp-pashov-audit-group-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66184PatchTest is Test {
    /// Same attack, patched pool: the second half-withdraw pays no RAAC, so the
    /// Exploit's own check that it took 200 RAAC fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StablePool pool = e.pool();
        Token raac = e.raacToken();
        address victim = e.victim();

        vm.expectRevert(bytes("second withdraw steals another 50"));
        e.run();

        // The revert rolled everything back: the pool still holds all 300 RAAC.
        assertEq(raac.balanceOf(address(e)), 0, "attacker got no RAAC");
        assertEq(raac.balanceOf(address(pool)), 300 ether, "pool keeps 300 RAAC");

        // Replay the two half withdraws as the Exploit, without its final asserts.
        vm.startPrank(address(e));
        pool.withdraw(75 ether);
        assertEq(raac.balanceOf(address(e)), 150 ether, "first half pays the fair 150");
        pool.withdraw(75 ether);
        vm.stopPrank();
        assertEq(raac.balanceOf(address(e)), 150 ether, "second half pays nothing more");
        assertEq(raac.balanceOf(address(pool)), 150 ether, "150 RAAC left for the other LP");

        // The other LP can still collect its full 150 RAAC entitlement.
        assertEq(pool.calculateRaacRewards(victim), 150 ether, "victim entitlement intact");
        vm.prank(victim);
        pool.withdraw(150 ether);
        assertEq(raac.balanceOf(victim), 150 ether, "victim receives 150 RAAC");
        assertEq(raac.balanceOf(address(pool)), 0, "pool fully distributed");
    }

    /// Honest flow: rewards are split by deposit share, later rewards go to whoever is
    /// deposited when they arrive, and a late depositor does not share earlier rewards.
    function test_patched_rewardsSplitByShareOverTime() public {
        Token r = new Token("R");
        Token de = new Token("DE");
        Token raac = new Token("RAAC");
        StablePool pool = new StablePool(de, r, raac);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        address carol = address(0xCA201);

        pool.seed(alice, 100 ether);
        pool.seed(bob, 300 ether);
        r.mint(address(pool), 1000 ether);
        raac.mint(address(pool), 400 ether); // 1 RAAC per deToken

        assertEq(pool.calculateRaacRewards(alice), 100 ether, "alice accrued 100");
        assertEq(pool.calculateRaacRewards(bob), 300 ether, "bob accrued 300");

        // Alice exits in two halves: 100 RAAC in total, not more.
        vm.startPrank(alice);
        pool.withdraw(50 ether);
        pool.withdraw(50 ether);
        vm.stopPrank();
        assertEq(raac.balanceOf(alice), 100 ether, "alice paid exactly 100");
        assertEq(r.balanceOf(alice), 100 ether, "alice principal returned");

        // Carol joins after the first rewards: she must not share them.
        pool.seed(carol, 100 ether);
        assertEq(pool.calculateRaacRewards(carol), 0, "carol has no past rewards");

        // New rewards arrive and are split between bob (300) and carol (100).
        raac.mint(address(pool), 200 ether);
        assertEq(pool.calculateRaacRewards(bob), 450 ether, "bob 300 + 150");
        assertEq(pool.calculateRaacRewards(carol), 50 ether, "carol 50");

        vm.prank(bob);
        pool.withdraw(300 ether);
        vm.prank(carol);
        pool.withdraw(100 ether);
        assertEq(raac.balanceOf(bob), 450 ether, "bob paid 450");
        assertEq(raac.balanceOf(carol), 50 ether, "carol paid 50");
        assertEq(raac.balanceOf(address(pool)), 0, "all 600 RAAC distributed");
    }
}
