// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched AaveStrategy.compound (patch/fix.diff): after claimRewards stakes the
// incentive into stkAAVE, compound redeems that balance back to free AAVE.
// Code4rena H-41's recommendation. The Exploit and its run() checks are unchanged.
import "../patch/src/test/27531-h-41-rewards-compounded-in-aavestrategy-are-unredeemable-cod.sol";

// Patch verification for finding 27531 (AaveStrategy rewards stuck as stkAAVE).
// The control (compound locks the reward on the original code) is the PoC's own
// test, test/27531-h-41-rewards-compounded-in-aavestrategy-are-unredeemable-cod_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding27531PatchTest is Test {
    /// Same run, patched strategy: redeem turns the 500 stkAAVE into free AAVE, so
    /// run()'s check that the reward stayed staked reverts and the claim rolls back.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        AaveStrategy strategy = exp.strategy();
        MockERC20 aave = exp.aave();
        StakingRewardToken stk = exp.stk();
        IncentivesController ic = exp.ic();

        assertEq(stk.balanceOf(address(strategy)), 0, "no stk before");
        assertEq(aave.balanceOf(address(strategy)), 0, "no AAVE before");
        assertEq(ic.pending(address(strategy)), exp.REWARD(), "500 pending");

        vm.expectRevert(bytes("harm: rewards staked as stkAAVE"));
        exp.run();

        // The run reverted: incentives are still pending, and nothing is locked as stkAAVE.
        assertEq(exp.lockedStk(), 0, "recorded lockedStk");
        assertEq(stk.balanceOf(address(strategy)), 0, "stk not locked");
        assertEq(aave.balanceOf(address(strategy)), 0, "AAVE unmoved");
        assertEq(exp.weth().balanceOf(address(strategy)), 0, "WETH unmoved");
        assertEq(ic.pending(address(strategy)), exp.REWARD(), "reward still claimable");
        console2.log("patched run reverted; pending AAVE still");
        console2.log(ic.pending(address(strategy)));
    }

    /// An honest compound() redeems the incentive to free AAVE. A later incentive
    /// is redeemed the same way, and a compound with nothing pending leaves the AAVE put.
    function test_patched_compoundRedeemsToFreeAave() public {
        Exploit exp = new Exploit();
        AaveStrategy strategy = exp.strategy();
        MockERC20 aave = exp.aave();
        IncentivesController ic = exp.ic();

        strategy.compound();
        assertEq(strategy.stakedBalance(), 0, "stk redeemed");
        assertEq(aave.balanceOf(address(strategy)), exp.REWARD(), "500 AAVE free");
        assertEq(ic.pending(address(strategy)), 0, "incentives consumed");
        assertEq(exp.weth().balanceOf(address(strategy)), 0, "no swap in this reduction");
        console2.log("free AAVE after compound");
        console2.log(aave.balanceOf(address(strategy)));

        strategy.compound();
        assertEq(aave.balanceOf(address(strategy)), exp.REWARD(), "idle compound keeps AAVE");
        assertEq(strategy.stakedBalance(), 0, "still no stk");

        ic.setPending(address(strategy), 25 ether);
        strategy.compound();
        assertEq(aave.balanceOf(address(strategy)), exp.REWARD() + 25 ether, "second reward freed");
        assertEq(strategy.stakedBalance(), 0, "second reward not left as stk");
        assertEq(ic.pending(address(strategy)), 0, "second incentive consumed");
        console2.log("free AAVE after second reward");
        console2.log(aave.balanceOf(address(strategy)));
    }
}
