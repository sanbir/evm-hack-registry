// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingPool.withdraw
// calls updateStrategyRewards before it prices the shares, as Sigma Prime
// recommended. Everything else is the vulnerable file, including the Exploit
// and the run it performs. StakingPoolFixed is unchanged.
import "../patch/src/test/19489-staker-potentially-missing-out-on-rewards-or-losses-sigmapri.sol";

// Patch verification for finding 19489 (withdraw prices shares off totalStaked
// and skips pendingReward). The control (the short payment happens on the
// original code) is the PoC's own test,
// test/19489-staker-potentially-missing-out-on-rewards-or-losses-sigmapri_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19489PatchTest is Test {
    /// Same run, patched pool: withdraw pays 110e18, so the exploit's check that
    /// it was paid the bare 100e18 reverts and the short payment is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("paid is not 100e18"));
        e.run();

        // The run was rolled back: the staker was not paid 100e18, and the
        // pending reward was not left sitting in an emptied position.
        assertEq(e.paid(), 0, "short payment was not recorded");
        assertEq(e.fair(), 0, "fair snapshot rolled back");
        assertEq(e.pool().totalStaked(), 0, "pool stake rolled back");
        assertEq(e.pool().pendingReward(), 0, "nothing pending left behind");
        assertEq(e.asset().balanceOf(address(e)), 0, "staker received nothing");
        assertEq(e.asset().balanceOf(address(e.pool())), 0, "pool holds nothing");

        // The same positions, withdrawn on the patched pool, pay the fair 110e18.
        Asset asset = e.asset();
        StakingPool pool = e.pool();
        asset.mint(address(this), 1100 ether);
        pool.stake(address(0xBEEF), 900 ether);
        pool.stake(address(this), 100 ether);
        pool.earn(100 ether);
        assertEq(pool.fairAssets(address(this)), 110 ether, "fair is 110e18");
        assertEq(pool.totalStaked(), 1000 ether, "reward still pending before withdraw");

        uint256 beforeBal = asset.balanceOf(address(this));
        pool.withdraw(address(this));
        uint256 paid = asset.balanceOf(address(this)) - beforeBal;
        assertEq(paid, 110 ether, "patched withdraw pays 110e18");
        assertEq(pool.pendingReward(), 0, "reward folded in");
        assertEq(pool.totalStaked(), 1100 ether, "base includes the reward");
        console2.log("patched paid");
        console2.log(paid);
    }

    /// An honest withdrawal pays the stake when nothing is pending, and when a
    /// reward is pending each staker receives their share and the pool is emptied.
    function test_patched_withdrawPaysFairShare() public {
        Asset asset = new Asset();
        StakingPool idle = new StakingPool(asset);
        asset.mint(address(this), 1000 ether);
        idle.stake(address(0xBEEF), 900 ether);
        idle.stake(address(this), 100 ether);
        assertEq(idle.pendingReward(), 0, "nothing earned");

        uint256 beforeBal = asset.balanceOf(address(this));
        idle.withdraw(address(this));
        assertEq(asset.balanceOf(address(this)) - beforeBal, 100 ether, "no reward: stake returned");
        assertEq(idle.pendingReward(), 0, "still nothing pending");
        assertEq(idle.totalStaked(), 1000 ether, "base unchanged");

        StakingPool pool = new StakingPool(asset);
        asset.mint(address(this), 1100 ether);
        pool.stake(address(0xBEEF), 900 ether);
        pool.stake(address(this), 100 ether);
        pool.earn(100 ether);
        assertEq(pool.fairAssets(address(this)), 110 ether, "staker fair share");
        assertEq(pool.fairAssets(address(0xBEEF)), 990 ether, "other fair share");

        beforeBal = asset.balanceOf(address(this));
        pool.withdraw(address(this));
        assertEq(asset.balanceOf(address(this)) - beforeBal, 110 ether, "staker paid 110e18");
        assertEq(pool.pendingReward(), 0, "reward folded in by the first withdrawal");
        assertEq(pool.totalStaked(), 1100 ether, "reward is in the base");

        uint256 beefBefore = asset.balanceOf(address(0xBEEF));
        pool.withdraw(address(0xBEEF));
        assertEq(asset.balanceOf(address(0xBEEF)) - beefBefore, 990 ether, "other staker paid 990e18");
        assertEq(asset.balanceOf(address(pool)), 0, "pool empty");
        assertEq(pool.pendingReward(), 0, "nothing left pending");
    }
}
