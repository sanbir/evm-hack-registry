// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CurveConvex2Token's reward
// pool is no longer immutable and AbstractRewardManager.migrateRewardPool moves it in the
// same call that rewrites the reward-pool storage. Everything else, including the Exploit
// and the attack it runs, is the vulnerable file unchanged.
import "../patch/src/test/62486-h-5-migraterewardpool-fails-due-to-incompatible-storage-desi.sol";

// Patch verification for finding 62486 (Notional Exponent H-5: migrateRewardPool is
// ineffective because the strategy's reward pool is immutable).
// The control (the migration is ineffective on the original code) is the PoC's own test,
// test/62486-h-5-migraterewardpool-fails-due-to-incompatible-storage-desi_exp.sol.
//
// Run: forge test --offline -vv
contract MigrateRewardPoolPatchTest is Test {
    /// Same run, patched code: after the migration the fresh 100e18 deposit lands in the
    /// new pool, so the PoC's own harm check ("deposit did not go to old pool") reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockRewardPool oldPool = e.oldPool();
        MockRewardPool newPool = e.newPool();

        vm.expectRevert(bytes("deposit did not go to old pool"));
        e.run();

        // The revert rolls back run(); replay the same calls directly to assert the routing.
        AbstractRewardManager mgr = new AbstractRewardManager();
        CurveConvex2Token strategy = new CurveConvex2Token(IRewardPool(address(oldPool)));
        mgr.setStrategy(strategy);
        mgr.initRewardPool(address(oldPool));
        mgr.migrateRewardPool(
            address(0x11), RewardPoolStorage({rewardPool: address(newPool), lastClaimTimestamp: 0, forceClaimAfter: 0})
        );
        strategy.depositLp(100 ether);

        assertEq(mgr.rewardPoolInStorage(), address(newPool), "storage migrated");
        assertEq(address(strategy.rewardPool()), address(newPool), "strategy follows the migration");
        assertEq(oldPool.staked(), 0, "nothing lands in the deprecated pool");
        assertEq(newPool.staked(), 100 ether, "fresh deposit reaches the new pool");
        assertEq(e.marker().balanceOf(address(0xD00d)), 0, "no misdirected LP recorded");
    }

    /// Normal operation still works: deposits go to the initial pool before any migration,
    /// a migration moves both the staked LP and all later deposits, and a second migration
    /// works too.
    function test_patched_depositsFollowEachMigration() public {
        MockRewardPool p1 = new MockRewardPool();
        MockRewardPool p2 = new MockRewardPool();
        MockRewardPool p3 = new MockRewardPool();
        AbstractRewardManager mgr = new AbstractRewardManager();
        CurveConvex2Token strategy = new CurveConvex2Token(IRewardPool(address(p1)));
        mgr.setStrategy(strategy);
        assertEq(strategy.rewardManager(), address(mgr), "strategy bound to its manager");

        // initial setup, as the interface's NatSpec describes: migrate from "no pool" to p1
        mgr.migrateRewardPool(address(0x11), RewardPoolStorage({rewardPool: address(p1), lastClaimTimestamp: 0, forceClaimAfter: 0}));
        strategy.depositLp(40 ether);
        assertEq(p1.staked(), 40 ether, "deposit into the initial pool");

        // the manager holds 40 LP (the staked balance) and migrates it to p2
        mgr.setPoolTokenBalance(40 ether);
        mgr.migrateRewardPool(address(0x11), RewardPoolStorage({rewardPool: address(p2), lastClaimTimestamp: 0, forceClaimAfter: 7 days}));
        assertEq(p1.staked(), 0, "old pool emptied");
        assertEq(p2.staked(), 40 ether, "staked LP moved to the new pool");
        strategy.depositLp(10 ether);
        assertEq(p2.staked(), 50 ether, "later deposit follows the migration");

        // a second migration
        mgr.setPoolTokenBalance(50 ether);
        mgr.migrateRewardPool(address(0x11), RewardPoolStorage({rewardPool: address(p3), lastClaimTimestamp: 0, forceClaimAfter: 0}));
        strategy.depositLp(5 ether);
        assertEq(p2.staked(), 0, "second old pool emptied");
        assertEq(p3.staked(), 55 ether, "all LP in the latest pool");
        assertEq(address(strategy.rewardPool()), address(p3), "strategy on the latest pool");
    }

    /// Only the bound reward manager can move the strategy's pool, and the binding is one-time.
    function test_patched_onlyRewardManagerMovesStrategyPool() public {
        MockRewardPool p1 = new MockRewardPool();
        MockRewardPool evil = new MockRewardPool();
        AbstractRewardManager mgr = new AbstractRewardManager();
        CurveConvex2Token strategy = new CurveConvex2Token(IRewardPool(address(p1)));
        mgr.setStrategy(strategy);

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("only reward manager"));
        strategy.migrateRewardPool(IRewardPool(address(evil)));

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("reward manager already bound"));
        strategy.bindRewardManager();

        assertEq(address(strategy.rewardPool()), address(p1), "pool unchanged");
    }
}
