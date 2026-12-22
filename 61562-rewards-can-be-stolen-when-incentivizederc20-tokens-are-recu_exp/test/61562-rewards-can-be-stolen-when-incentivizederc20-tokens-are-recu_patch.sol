// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): each IncentivizedERC20
// deploys a transferable IncentivizedWrapper, underlying transfers succeed only
// when that wrapper is the sender or the recipient, and claim for the wrapper
// pays the wrapper, which then pays the wrapper-token holder. Everything else is
// the vulnerable file, including IncentiveLogicFixed, the Exploit and the attack
// it runs.
import "../patch/src/test/61562-rewards-can-be-stolen-when-incentivizederc20-tokens-are-recu.sol";

// Patch verification for finding 61562 (recycled IncentivizedERC20 lets anyone claim
// the reward token). The control (the attack succeeds on the original code) is the
// PoC's own test, test/61562-rewards-can-be-stolen-when-incentivizederc20-tokens-are-recu_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61562PatchTest is Test {
    /// Same attack, patched LP: recycling the raw token into the pool manager
    /// reverts, so the caller never claims the 100e18 reward pot.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken reward = e.reward();
        IncentiveLogic logic = e.logic();
        IncentivizedERC20 lp = e.lp();
        PoolManager manager = e.manager();
        LpHolder holder = e.holder();

        vm.expectRevert(bytes("wrap"));
        e.run();

        // run() rolled back: nothing minted, deposited, or claimed.
        assertEq(reward.balanceOf(address(e)), 0, "caller took 0");
        assertEq(reward.balanceOf(address(logic)), 0, "logic holds 0 after rollback");
        assertEq(lp.balanceOf(address(holder)), 0, "holder LP rolled back");

        // Replay the run's steps on the same patched contracts. Recycle still
        // reverts, the holder keeps the liquidity, and the holder can claim.
        vm.startPrank(address(e));
        reward.mint(address(e), 100 ether);
        reward.approve(address(logic), 100 ether);
        logic.depositRewards(address(reward), 100 ether);
        lp.mint(address(holder), 100 ether);
        logic.credit(e.POOL_ID(), address(holder), 100 ether);
        vm.stopPrank();
        holder.approveToken(address(lp), address(manager), 100 ether);

        vm.expectRevert(bytes("wrap"));
        manager.recycle(address(lp), address(holder), 100 ether);

        assertEq(lp.balanceOf(address(holder)), 100 ether, "holder keeps LP");
        assertEq(lp.balanceOf(address(manager)), 0, "manager holds 0 LP");
        assertEq(logic.poolUserLiquidity(e.POOL_ID(), address(holder)), 100 ether, "holder keeps liq");
        assertEq(logic.poolUserLiquidity(e.POOL_ID(), address(manager)), 0, "manager liq 0");
        assertEq(reward.balanceOf(address(logic)), 100 ether, "pot still in logic");

        logic.claim(e.POOL_ID(), address(reward), address(holder), address(holder));
        assertEq(reward.balanceOf(address(holder)), 100 ether, "holder paid N");
        assertEq(reward.balanceOf(address(e)), 0, "caller still 0");
        assertEq(reward.balanceOf(address(manager)), 0, "manager paid 0");
        assertEq(logic.rewards(address(reward)), 0, "pot claimed by holder");
    }

    /// An honest holder still claims the pot. After wrap, a third-party claim
    /// for the wrapper cannot take the 100e18, and the wrapper-token holder
    /// receives it. Unwrap still returns the LP.
    function test_patched_holderClaimAndWrapStillWork() public {
        RewardToken reward = new RewardToken();
        IncentiveLogic logic = new IncentiveLogic();
        IncentivizedERC20 lp = new IncentivizedERC20(address(logic), bytes32(uint256(1)));
        IncentivizedWrapper wrapper = IncentivizedWrapper(lp.wrapper());
        LpHolder holder = new LpHolder();
        LpHolder other = new LpHolder();

        reward.mint(address(this), 100 ether);
        reward.approve(address(logic), 100 ether);
        logic.depositRewards(address(reward), 100 ether);
        lp.mint(address(holder), 100 ether);
        logic.credit(bytes32(uint256(1)), address(holder), 100 ether);

        holder.approveToken(address(lp), address(wrapper), 100 ether);
        vm.prank(address(holder));
        wrapper.wrap(100 ether);

        assertEq(lp.balanceOf(address(holder)), 0, "holder LP wrapped");
        assertEq(lp.balanceOf(address(wrapper)), 100 ether, "wrapper holds LP");
        assertEq(wrapper.balanceOf(address(holder)), 100 ether, "wrapper credit");
        assertEq(logic.poolUserLiquidity(bytes32(uint256(1)), address(wrapper)), 100 ether, "wrapper has liq");
        assertEq(logic.poolUserLiquidity(bytes32(uint256(1)), address(holder)), 0, "holder liq moved");

        vm.expectRevert(bytes("wrap"));
        logic.claim(bytes32(uint256(1)), address(reward), address(wrapper), address(this));
        assertEq(reward.balanceOf(address(this)), 0, "third party took 0");
        assertEq(reward.balanceOf(address(logic)), 100 ether, "pot still in logic");
        assertEq(logic.rewards(address(reward)), 100 ether, "pot unclaimed");

        vm.prank(address(holder));
        wrapper.transfer(address(other), 100 ether);
        assertEq(wrapper.balanceOf(address(holder)), 0, "wrapper tokens moved");
        assertEq(wrapper.balanceOf(address(other)), 100 ether, "other holds wrapper");

        vm.prank(address(holder));
        vm.expectRevert(bytes("holder"));
        wrapper.claimRewards(address(reward));

        vm.prank(address(other));
        wrapper.claimRewards(address(reward));
        assertEq(reward.balanceOf(address(other)), 100 ether, "wrapper holder paid N");
        assertEq(reward.balanceOf(address(holder)), 0, "original holder paid 0 after transfer");
        assertEq(reward.balanceOf(address(this)), 0, "third party still 0");
        assertEq(reward.balanceOf(address(logic)), 0, "logic emptied");

        vm.prank(address(other));
        wrapper.unwrap(100 ether);

        assertEq(lp.balanceOf(address(other)), 100 ether, "unwrap returns LP");
        assertEq(wrapper.balanceOf(address(other)), 0, "wrapper credit cleared");
        assertEq(logic.poolUserLiquidity(bytes32(uint256(1)), address(other)), 100 ether, "unwrap restores liq");
    }

    /// An EOA holder (no code, so no lp() getter) still claims directly, and
    /// can wrap and claim through the wrapper.
    function test_patched_eoaHolderClaims() public {
        address alice = makeAddr("alice");
        RewardToken reward = new RewardToken();
        IncentiveLogic logic = new IncentiveLogic();
        IncentivizedERC20 lp = new IncentivizedERC20(address(logic), bytes32(uint256(1)));
        IncentivizedWrapper wrapper = IncentivizedWrapper(lp.wrapper());

        reward.mint(address(this), 200 ether);
        reward.approve(address(logic), 200 ether);
        logic.depositRewards(address(reward), 100 ether);
        lp.mint(alice, 100 ether);
        logic.credit(bytes32(uint256(1)), alice, 100 ether);

        vm.prank(alice);
        logic.claim(bytes32(uint256(1)), address(reward), alice, alice);
        assertEq(reward.balanceOf(alice), 100 ether, "EOA holder paid N");
        assertEq(logic.rewards(address(reward)), 0, "pot claimed");

        logic.depositRewards(address(reward), 100 ether);
        vm.startPrank(alice);
        lp.approve(address(wrapper), 100 ether);
        wrapper.wrap(100 ether);
        wrapper.claimRewards(address(reward));
        vm.stopPrank();
        assertEq(reward.balanceOf(alice), 200 ether, "EOA wrapper holder paid second N");
        assertEq(reward.balanceOf(address(wrapper)), 0, "wrapper forwards all");
        assertEq(lp.balanceOf(address(wrapper)), 100 ether, "wrapper holds LP");
    }
}
