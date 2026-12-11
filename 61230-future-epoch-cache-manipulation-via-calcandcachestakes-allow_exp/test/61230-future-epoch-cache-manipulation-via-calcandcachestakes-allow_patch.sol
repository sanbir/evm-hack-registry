// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Middleware.calcAndCacheStakes()
// reverts with AvalancheL1Middleware__CannotCacheFutureEpoch(epoch) when epoch > getCurrentEpoch(),
// the fix Suzaku shipped in suzaku-core commit 32b1a6c. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/61230-future-epoch-cache-manipulation-via-calcandcachestakes-allow.sol";

// Patch verification for finding 61230 (future-epoch cache in calcAndCacheStakes).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61230-future-epoch-cache-manipulation-via-calcandcachestakes-allow_exp.sol.
//
// Run offline: forge test --offline -vv
contract FutureEpochCachePatchTest is Test {
    address constant HONEST = address(0xB0B);

    /// Same attack, patched Middleware: caching epoch 5 while the current epoch is 1
    /// reverts, so no stake is frozen and nothing is paid from a stale snapshot.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Middleware middleware = exploit.middleware();
        Token reward = exploit.reward();
        assertEq(middleware.getCurrentEpoch(), 1, "setup: current epoch is 1");

        vm.expectRevert(abi.encodeWithSelector(AvalancheL1Middleware__CannotCacheFutureEpoch.selector, uint48(5)));
        exploit.run();

        // No future cache was written and no reward was paid.
        assertFalse(middleware.totalStakeCached(5, 1), "epoch 5 is not cached");
        assertEq(middleware.totalStakeCache(5, 1), 0, "no cached total for epoch 5");
        assertEq(middleware.operatorStakeCache(5, 1, address(exploit)), 0, "no cached attacker stake");
        assertEq(exploit.paid(), 0, "nothing paid");
        assertEq(reward.balanceOf(address(exploit)), 0, "attacker holds no RWD");
        assertEq(reward.balanceOf(HONEST), 0, "honest operator not shorted");
    }

    /// Same steps as the attack, but the future-epoch cache attempt is rejected on its own:
    /// the epoch 5 claim then reads the live stakes and pays the fair 200 / 1000 split.
    function test_patched_futureEpochClaimUsesLiveStake() public {
        Token reward = new Token();
        Middleware middleware = new Middleware(reward);
        address attacker = address(this);

        middleware.setOperators(attacker, HONEST);
        middleware.setStake(attacker, 100 ether);
        middleware.setStake(HONEST, 100 ether);

        vm.expectRevert(abi.encodeWithSelector(AvalancheL1Middleware__CannotCacheFutureEpoch.selector, uint48(5)));
        middleware.calcAndCacheStakes(5, 1);
        assertFalse(middleware.totalStakeCached(5, 1), "flag stays clear");

        middleware.setStake(attacker, 20 ether);
        assertEq(middleware.getOperatorStake(attacker, 5, 1), 20 ether, "epoch 5 reads the live 20");

        reward.mint(address(middleware), 1200 ether);
        uint256 paidAttacker = middleware.claim(attacker, 5, 1, 1200 ether);
        uint256 paidHonest = middleware.claim(HONEST, 5, 1, 1200 ether);

        assertEq(paidAttacker, 200 ether, "attacker gets the fair 200");
        assertEq(paidHonest, 1000 ether, "honest operator gets 1000");
        assertEq(reward.balanceOf(attacker), 200 ether, "attacker balance");
        assertEq(reward.balanceOf(HONEST), 1000 ether, "honest balance");
    }

    /// Caching the current and past epochs still works: the snapshot is written and
    /// a later stake change does not alter it.
    function test_patched_currentAndPastEpochsStillCache() public {
        Token reward = new Token();
        Middleware middleware = new Middleware(reward);
        address op = address(this);

        middleware.setOperators(op, HONEST);
        middleware.setStake(op, 100 ether);
        middleware.setStake(HONEST, 100 ether);

        assertEq(middleware.calcAndCacheStakes(1, 1), 200 ether, "current epoch cached");
        assertEq(middleware.calcAndCacheStakes(0, 1), 200 ether, "past epoch cached");
        assertTrue(middleware.totalStakeCached(1, 1), "epoch 1 flag set");
        assertTrue(middleware.totalStakeCached(0, 1), "epoch 0 flag set");
        assertEq(middleware.lastEpochStart(), 0, "last cached epoch start (epoch 0)");

        middleware.setStake(op, 20 ether);
        assertEq(middleware.getOperatorStake(op, 1, 1), 100 ether, "epoch 1 keeps its snapshot");
        assertEq(middleware.getTotalStake(1, 1), 200 ether, "epoch 1 total snapshot");
        assertEq(middleware.getOperatorStake(op, 2, 1), 20 ether, "uncached epoch reads live stake");
    }
}
