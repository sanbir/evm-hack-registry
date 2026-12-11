// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DSRStrategy.getRewards divides
// balanceOf(receiver) * convertToAssets(1e18) by 1e18, as Pashov's C-02 recommendation asks.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/44979-c-02-incorrect-reward-calculation-due-to-decimal-handling-pa.sol";

// Patch verification for finding 44979 (DSRStrategy.getRewards is 1e18 times too large).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44979-c-02-incorrect-reward-calculation-due-to-decimal-handling-pa_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44979PatchTest is Test {
    /// Same attack, patched strategy: getRewards returns 0, sharePrice stays 1e18, and the
    /// exploit's check that the price collapsed to 1 reverts the whole run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SDai token = e.token();
        DepositUSD vault = e.vault();
        DSRStrategy strategy = e.strategy();
        Victim victim = e.victim();

        vm.expectRevert(bytes("inflated price"));
        e.run();

        // Rolled back: the early depositor keeps exactly its 1 sDAI, nobody was diluted.
        assertEq(token.balanceOf(address(e)), 1 ether, "early depositor holds only its own 1 sDAI");
        assertEq(token.balanceOf(address(vault)), 0, "vault untouched");
        assertEq(vault.nMinted(), 0, "no shares minted");
        assertEq(vault.sharePrice(), 1e18, "price unchanged");

        // The state the exploit builds, step by step, with the patched strategy.
        vm.startPrank(address(e));
        token.approve(address(vault), 1 ether);
        uint256 earlyShares = vault.deposit(1 ether);
        vm.stopPrank();
        DSRStrategy.StrategyStruct memory snap = DSRStrategy.StrategyStruct(1 ether, 0, 0);
        assertEq(strategy.getRewards(address(vault), snap), 0, "no phantom rewards");
        vault.updateRewards();
        assertEq(vault.sharePrice(), 1e18, "sharePrice stays 1e18");

        token.mint(address(victim), 1 ether);
        victim.deposit(vault, token, 1 ether);
        assertEq(vault.balanceOf(address(victim)), 1 ether, "later depositor gets a full 1e18 shares");

        vm.prank(address(e));
        uint256 got = vault.withdraw(earlyShares);
        assertEq(got, 1 ether, "early depositor withdraws only its own 1 sDAI");
        assertEq(token.balanceOf(address(vault)), 1 ether, "later deposit stays in the vault");
        console2.log("patched sharePrice", vault.sharePrice());
        console2.log("later depositor shares", vault.balanceOf(address(victim)));
        console2.log("early depositor withdrew", got);
    }

    /// Real yield is still counted: when the vault holds more sDAI than the strategy
    /// has booked, getRewards reports exactly the difference, in 18 decimals.
    function test_patched_rewardsTrackRealYield() public {
        SDai token = new SDai();
        DSRStrategy strategy = new DSRStrategy(token);
        DepositUSD vault = new DepositUSD(token, strategy);
        token.mint(address(this), 10 ether);
        token.approve(address(vault), 10 ether);
        assertEq(vault.deposit(10 ether), 10 ether, "first deposit 1:1");

        // 0.5 sDAI of yield lands in the vault.
        token.mint(address(vault), 0.5 ether);
        DSRStrategy.StrategyStruct memory snap = DSRStrategy.StrategyStruct(10 ether, 0, 0);
        assertEq(strategy.getRewards(address(vault), snap), 0.5 ether, "reward = real yield");

        vault.updateRewards();
        assertEq(vault.rewardsClaimed(), 0.5 ether, "rewards booked");
        uint256 expectedPrice = uint256(10 ether) * 1e18 / 10.5 ether;
        assertEq(vault.sharePrice(), expectedPrice, "sharePrice = shares / (deposits + yield)");

        // A refresh with no new yield books nothing more.
        vault.updateRewards();
        assertEq(vault.rewardsClaimed(), 0.5 ether, "no double counting");

        // A later depositor of 1 sDAI gets shares at the yield-adjusted price.
        Victim v = new Victim();
        token.mint(address(v), 1 ether);
        v.deposit(vault, token, 1 ether);
        assertEq(vault.balanceOf(address(v)), expectedPrice, "about 0.952 shares for 1 sDAI");
    }
}
