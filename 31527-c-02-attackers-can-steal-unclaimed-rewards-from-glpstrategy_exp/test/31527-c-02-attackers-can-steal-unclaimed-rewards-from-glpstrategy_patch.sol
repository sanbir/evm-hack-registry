// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GlpStrategy.pendingRewards
// adds gmx.claimable(address(this)) to the harvested-but-unswapped rewards, so
// _currentBalance (sGLP on hand + pendingRewards) counts rewards still on GMX, as Tapioca's
// fix did. Everything else is the vulnerable file unchanged, including the Exploit and its run.
import "../patch/src/test/31527-c-02-attackers-can-steal-unclaimed-rewards-from-glpstrategy.sol";

// Patch verification for finding 31527 (GlpStrategy share price ignores GMX-claimable rewards).
// The control (the theft happens on the original code) is the PoC's own test,
// test/31527-c-02-attackers-can-steal-unclaimed-rewards-from-glpstrategy_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding31527PatchTest is Test {
    address internal constant VICTIM = 0x000000000000000000000000000000000000bEEF;

    /// Same run, patched strategy: the accounted balance already holds the 500 sGLP still
    /// on GMX, so the exploit's check that it reads the short 1,000 fails before any deposit.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SGLP sglp = e.sglp();
        GlpStrategy strategy = e.strategy();
        YieldBox yieldBox = e.yieldBox();
        GmxRewards gmx = e.gmx();

        vm.expectRevert(bytes("balance already includes GMX"));
        e.run();

        // Nothing moved: the attacker keeps its 9,000, the strategy its 1,000 plus 500 claimable.
        assertEq(sglp.balanceOf(address(e)), 9000e18, "attacker still holds only its deposit");
        assertEq(sglp.balanceOf(address(strategy)), 1000e18, "strategy sGLP untouched");
        assertEq(gmx.claimable(address(strategy)), 500e18, "rewards still claimable");
        assertEq(strategy.pendingRewards(), 500e18, "pendingRewards counts the 500 on GMX");
        assertEq(yieldBox.totalSupply(), 1000e18, "no shares minted");
        assertEq(strategy.currentBalance(), 1500e18, "share price counts the 500 on GMX");
        assertEq(yieldBox.preview(VICTIM), 1500e18, "existing depositor owns principal plus rewards");

        // The same deposit the exploit would make, done directly against the patched strategy:
        // 6,000 shares, 9,000 back, no profit, and the existing depositor keeps 1,500.
        vm.prank(address(e));
        sglp.transfer(address(this), 9000e18);
        sglp.approve(address(yieldBox), type(uint256).max);
        uint256 share = yieldBox.deposit(9000e18);
        assertEq(share, 6000e18, "9000 * 1000 / 1500");
        uint256 out = yieldBox.withdraw(share);
        assertEq(out, 9000e18, "deposit back, no rewards taken");
        assertEq(yieldBox.preview(VICTIM), 1500e18, "victim keeps 1,500");
        console2.log("patched shares minted for 9000 sGLP", share / 1e18);
        console2.log("patched withdrawn", out / 1e18);
        console2.log("victim preview", yieldBox.preview(VICTIM) / 1e18);
    }

    /// The patched strategy still prices deposits and withdrawals correctly: with nothing
    /// claimable it is 1:1 as before, harvesting no longer moves the share price, and a
    /// depositor who joins after rewards accrue earns none of them.
    function test_patched_depositWithdrawAndHarvestKeepSharePrice() public {
        SGLP sglp = new SGLP();
        GmxRewards gmx = new GmxRewards();
        GlpStrategy strategy = new GlpStrategy(address(sglp), address(gmx));
        YieldBox yieldBox = new YieldBox(address(sglp), address(strategy));
        sglp.mint(address(this), 10_000e18);
        sglp.approve(address(yieldBox), type(uint256).max);

        // Nothing claimable: first deposit is 1:1, a second deposit too.
        assertEq(yieldBox.deposit(1000e18), 1000e18, "first deposit 1:1");
        assertEq(strategy.currentBalance(), 1000e18, "balance = sGLP held");
        assertEq(yieldBox.deposit(1000e18), 1000e18, "second deposit 1:1, nothing claimable");

        // 1,000 sGLP of rewards accrue on GMX: the share price rises before the harvest.
        gmx.setClaimable(address(strategy), 1000e18);
        assertEq(strategy.currentBalance(), 3000e18, "claimable counted");
        assertEq(yieldBox.preview(address(this)), 3000e18, "holder owns principal plus rewards");

        // Harvest converts the claimable into sGLP without changing the accounted balance.
        strategy.harvest();
        assertEq(gmx.claimable(address(strategy)), 0, "claimed");
        assertEq(sglp.balanceOf(address(strategy)), 3000e18, "rewards now held as sGLP");
        assertEq(strategy.pendingRewards(), 0, "nothing left pending after the harvest");
        assertEq(strategy.currentBalance(), 3000e18, "share price unchanged by harvest");

        // A later depositor pays the post-reward price and gets exactly its deposit back.
        address bob = address(0xB0B);
        sglp.mint(bob, 1500e18);
        vm.startPrank(bob);
        sglp.approve(address(yieldBox), type(uint256).max);
        uint256 bobShares = yieldBox.deposit(1500e18);
        assertEq(bobShares, 1000e18, "1500 * 2000 / 3000");
        assertEq(yieldBox.withdraw(bobShares), 1500e18, "bob gets his deposit back");
        vm.stopPrank();

        // The original holder still redeems everything, rewards included.
        assertEq(yieldBox.withdraw(2000e18), 3000e18, "holder redeems 3,000");
        assertEq(sglp.balanceOf(address(strategy)), 0, "strategy emptied");
    }
}
