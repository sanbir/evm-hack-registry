// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// GiantMevAndFeesPool.bringUnusedETHBackIntoGiantPool restores idleETH after
// the vault burn, as Stakehouse did in lsd-contracts. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/43033-h-10-giantmevandfeespoolbringunusedethbackintogiantpool-func.sol";

// Patch verification for finding 43033 (H-10: bringUnusedETHBackIntoGiantPool
// never increments idleETH). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/43033-h-10-giantmevandfeespoolbringunusedethbackintogiantpool-func_exp.sol.
//
// Run offline: forge test --offline -vv
contract GiantMevIdleETHStealPatchTest is Test {
    /// Same attack, patched pool: bring-back restores idleETH, so
    /// totalRewardsReceived stays 0 and the exploit's phantom-reward check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GiantMevAndFeesPool pool = e.pool();
        Depositor victim = e.victim();
        Depositor attacker = e.attacker();
        uint256 depositAmount = e.DEPOSIT_AMOUNT();

        vm.deal(address(victim), depositAmount);
        vm.deal(address(attacker), depositAmount);
        victim.deposit(pool, depositAmount);
        attacker.deposit(pool, depositAmount);

        assertEq(pool.idleETH(), 8 ether, "both deposits idle");
        assertEq(address(pool).balance, 8 ether);

        vm.expectRevert(bytes("phantom rewards equal returned capital"));
        e.run();

        // run() rolled back: both deposits still sit in the pool, nobody claimed.
        assertEq(address(pool).balance, 8 ether, "pool keeps both deposits");
        assertEq(pool.idleETH(), 8 ether, "idleETH still tracks the deposits");
        assertEq(attacker.totalReceived(), 0, "attacker claimed nothing");
        assertEq(victim.totalReceived(), 0, "victim claimed nothing");
        assertEq(pool.totalRewardsReceived(), 0, "no phantom rewards");
    }

    /// Honest bring-back restores idleETH, invents no rewards, and still pays
    /// real ETH that later arrives as rewards.
    function test_patched_bringBackKeepsIdleETHAndPaysRealRewards() public {
        GiantMevAndFeesPool pool = new GiantMevAndFeesPool();
        StakingFundsVault vault = new StakingFundsVault();
        Depositor userA = new Depositor();
        Depositor userB = new Depositor();

        vm.deal(address(userA), 4 ether);
        vm.deal(address(userB), 4 ether);
        userA.deposit(pool, 4 ether);
        userB.deposit(pool, 4 ether);

        pool.depositETHForStakingViaVault(vault, 4 ether);
        assertEq(pool.idleETH(), 4 ether, "staked capital is not idle");
        assertEq(address(pool).balance, 4 ether);

        pool.bringUnusedETHBackIntoGiantPool(vault, 4 ether);
        assertEq(address(pool).balance, 8 ether, "unused ETH returned");
        assertEq(pool.idleETH(), 8 ether, "returned ETH is idle again");
        assertEq(pool.totalRewardsReceived(), 0, "bring-back is not a reward");

        userA.claim(pool, address(userA));
        userB.claim(pool, address(userB));
        assertEq(userA.totalReceived(), 0, "no phantom payout to A");
        assertEq(userB.totalReceived(), 0, "no phantom payout to B");
        assertEq(address(pool).balance, 8 ether, "principal still in the pool");

        // Real rewards still distribute: 2 ETH sent in is split across the two LPs.
        vm.deal(address(this), 2 ether);
        (bool ok,) = address(pool).call{value: 2 ether}("");
        assertTrue(ok, "reward ETH accepted");
        assertEq(pool.totalRewardsReceived(), 2 ether, "only the donated ETH is rewards");

        userA.claim(pool, address(userA));
        userB.claim(pool, address(userB));
        assertEq(userA.totalReceived(), 1 ether, "A gets half the real rewards");
        assertEq(userB.totalReceived(), 1 ether, "B gets half the real rewards");
        assertEq(address(pool).balance, 8 ether, "principal remains after reward claims");
        assertEq(pool.idleETH(), 8 ether, "idleETH unchanged by reward claims");
    }
}
