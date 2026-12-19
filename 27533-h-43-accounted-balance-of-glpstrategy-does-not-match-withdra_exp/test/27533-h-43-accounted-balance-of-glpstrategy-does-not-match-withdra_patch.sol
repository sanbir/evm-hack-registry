// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GlpStrategy._currentBalance
// returns free GLP plus pendingRewards, as Code4rena H-43 recommends. Everything else
// is the vulnerable file, including Exploit.run.
import "../patch/src/test/27533-h-43-accounted-balance-of-glpstrategy-does-not-match-withdra.sol";

// Patch verification for finding 27533 (GlpStrategy.currentBalance ignores unclaimed rewards).
// The control (the theft happens on the original code) is the PoC's own test,
// test/27533-h-43-accounted-balance-of-glpstrategy-does-not-match-withdra_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding27533PatchTest is Test {
    /// Same run, patched strategy: after 1000 GLP of rewards accrue, currentBalance is
    /// 2000, so the exploit's check that pending rewards are invisible reverts.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        GlpStrategy strategy = exp.strategy();
        YieldBox yb = exp.yb();
        MockERC20 glp = exp.glp();
        address victim = exp.VICTIM();

        uint256 victimShares = yb.balanceOf(victim);
        uint256 strategyGlp = glp.balanceOf(address(strategy));
        uint256 attackerGlp = glp.balanceOf(address(exp));
        uint256 victimWallet = glp.balanceOf(victim);
        uint256 pending = strategy.pendingRewards();
        uint256 attackerShares = yb.balanceOf(address(exp));

        vm.expectRevert(bytes("pending ignored"));
        exp.run();

        assertEq(exp.profit(), 0, "no profit");
        assertEq(yb.balanceOf(victim), victimShares, "victim shares unchanged");
        assertEq(victimShares, exp.VICTIM_DEPOSIT(), "victim still has 1000 shares");
        assertEq(glp.balanceOf(address(strategy)), strategyGlp, "strategy GLP unchanged");
        assertEq(strategyGlp, exp.VICTIM_DEPOSIT(), "strategy still holds the 1000 deposit");
        assertEq(glp.balanceOf(address(exp)), attackerGlp, "attacker GLP unchanged");
        assertEq(attackerGlp, exp.ATTACKER_DEPOSIT(), "attacker still holds the undeposited 1000");
        assertEq(glp.balanceOf(victim), victimWallet, "victim wallet unchanged");
        assertEq(strategy.pendingRewards(), pending, "pending still 0");
        assertEq(pending, 0, "rewards were not accrued");
        assertEq(yb.balanceOf(address(exp)), attackerShares, "attacker minted no shares");
        assertEq(attackerShares, 0, "attacker shares stay 0");
        assertEq(strategy.currentBalance(), exp.VICTIM_DEPOSIT(), "NAV is the free GLP");

        console2.log("patched profit");
        console2.log(exp.profit());
        console2.log("victim shares");
        console2.log(yb.balanceOf(victim));
        console2.log("strategy GLP");
        console2.log(glp.balanceOf(address(strategy)));
    }

    /// Honest deposits are priced on free GLP plus pending rewards. A second depositor
    /// who arrives while rewards are pending does not take them; harvest does not change NAV.
    function test_patched_depositPricesPendingRewards() public {
        MockERC20 glp = new MockERC20();
        GlpStrategy strategy = new GlpStrategy(glp);
        YieldBox yb = new YieldBox(strategy);
        address victim = address(0xBEEF);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        glp.mint(address(this), 4000 ether);
        glp.approve(address(strategy), type(uint256).max);

        uint256 victimShares = yb.depositAsset(address(this), victim, 1000 ether);
        assertEq(victimShares, 1000 ether, "first deposit is 1:1");
        assertEq(strategy.currentBalance(), 1000 ether, "no pending yet");
        assertEq(strategy.currentBalance(), glp.balanceOf(address(strategy)) + strategy.pendingRewards(), "nav");

        // No rewards: a second depositor is priced 1:1 and can withdraw exactly that amount.
        uint256 aliceShares = yb.depositAsset(address(this), alice, 1000 ether);
        assertEq(aliceShares, 1000 ether, "no pending: 1:1");
        uint256 aliceOut = yb.withdrawAsset(alice, alice, aliceShares);
        assertEq(aliceOut, 1000 ether, "alice withdraws her deposit");
        assertEq(glp.balanceOf(alice), 1000 ether, "alice received 1000");
        assertEq(yb.balanceOf(victim), 1000 ether, "victim shares untouched");
        assertEq(strategy.currentBalance(), 1000 ether, "strategy back to the victim deposit");

        strategy.accrueRewards(1000 ether);
        assertEq(strategy.pendingRewards(), 1000 ether, "pending stored");
        assertEq(strategy.currentBalance(), 2000 ether, "1000 free + 1000 pending");

        uint256 bobShares = yb.depositAsset(address(this), bob, 1000 ether);
        assertEq(bobShares, 500 ether, "priced against free + pending");
        assertEq(strategy.currentBalance(), 3000 ether, "2000 free + 1000 pending");

        uint256 nav = strategy.currentBalance();
        strategy.harvest();
        assertEq(strategy.pendingRewards(), 0, "harvest clears pending");
        assertEq(strategy.currentBalance(), nav, "harvest does not change NAV");
        assertEq(glp.balanceOf(address(strategy)), 3000 ether, "rewards minted into the free balance");

        uint256 bobOut = yb.withdrawAsset(bob, bob, bobShares);
        assertEq(bobOut, 1000 ether, "bob gets his deposit back");
        assertEq(glp.balanceOf(bob), 1000 ether, "bob received 1000");

        uint256 victimOut = yb.withdrawAsset(victim, victim, victimShares);
        assertEq(victimOut, 2000 ether, "victim keeps the deposit plus the rewards");
        assertEq(glp.balanceOf(victim), 2000 ether, "victim received 2000");
        assertEq(yb.totalSupply(), 0, "no shares left");
        assertEq(strategy.currentBalance(), 0, "strategy empty");
        assertEq(glp.balanceOf(address(strategy)), 0, "no GLP left");

        console2.log("bob shares");
        console2.log(bobShares);
        console2.log("bob out");
        console2.log(bobOut);
        console2.log("victim out");
        console2.log(victimOut);
    }
}
