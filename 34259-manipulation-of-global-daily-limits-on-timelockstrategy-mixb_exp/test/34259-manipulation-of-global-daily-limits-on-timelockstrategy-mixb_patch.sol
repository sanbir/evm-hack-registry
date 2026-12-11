// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TimeLockStrategy keeps the daily
// total per (asset, account) instead of one bucket per asset. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the redeems it runs.
import "../patch/src/test/34259-manipulation-of-global-daily-limits-on-timelockstrategy-mixb.sol";

// Patch verification for finding 34259 (global daily limits on TimeLockStrategy).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/34259-manipulation-of-global-daily-limits-on-timelockstrategy-mixb_exp.sol.
//
// Run offline: forge test --offline -vv
contract GlobalDailyLimitPatchTest is Test {
    /// Same attack, patched strategy: the attacker's 1000-token redeem only fills the
    /// attacker's own bucket, so the victim's 10-token redeem is instant and run()
    /// fails its own check that the victim was pushed to the 86400-second tier.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        Market market = e.market();
        address victim = address(e.victim());
        address attacker = address(e.attacker());

        vm.expectRevert(bytes("victim delay"));
        e.run();

        // Nothing is escrowed: the victim keeps their 10 tokens and no one is locked.
        assertEq(token.balanceOf(address(market)), 0, "market escrow");
        assertEq(token.balanceOf(victim), 10 ether, "victim balance");
        assertEq(market.pending(victim), 0, "victim pending");
        assertEq(market.readyAt(victim), 0, "victim readyAt");
        assertEq(token.balanceOf(attacker), 1000 ether, "attacker balance");

        // The same two redeems, made directly, give the victim the 0-second tier.
        uint256 attackerDelay = market.redeem(attacker, 1000 ether);
        uint256 victimDelay = market.redeem(victim, 10 ether);
        assertEq(attackerDelay, 3600, "attacker delay");
        assertEq(victimDelay, 0, "victim delay");
        assertEq(token.balanceOf(victim), 10 ether, "victim paid out at once");
        assertEq(market.pending(victim), 0, "victim not locked");
        assertEq(token.balanceOf(address(market)), 1000 ether, "only the attacker's 1000 escrowed");

        TimeLockStrategy strategy = e.strategy();
        (uint256 attackerDaily,) = strategy.accountData(address(token), attacker);
        (uint256 victimDaily,) = strategy.accountData(address(token), victim);
        assertEq(attackerDaily, 1000 ether, "attacker bucket");
        assertEq(victimDaily, 10 ether, "victim bucket");
    }

    /// The daily limit still binds each account: a user who redeems 1000 and then 10
    /// moves up the ladder on their own total, and the timelocked tokens can be claimed
    /// once the delay has passed.
    function test_patched_dailyLimitStillAppliesPerAccount() public {
        Asset token = new Asset();
        TimeLockStrategy strategy = new TimeLockStrategy();
        Market market = new Market(strategy, token);
        strategy.setController(address(market));
        strategy.setLimits(address(token), 100 ether, 1000 ether, 100 ether, 1000 ether);
        User whale = new User();
        User small = new User();
        token.mint(address(whale), 1010 ether);
        token.mint(address(small), 50 ether);
        whale.approveToken(token, address(market));
        small.approveToken(token, address(market));

        // Small redeems stay instant while the account's own total is within the minimum.
        assertEq(market.redeem(address(small), 50 ether), 0, "small instant");
        assertEq(token.balanceOf(address(small)), 50 ether, "small paid out");

        // The whale's own 1000 is mid tier; its next 10 sees its own 1010 and gets the max tier.
        assertEq(market.redeem(address(whale), 1000 ether), 3600, "whale mid tier");
        assertEq(market.redeem(address(whale), 10 ether), 86400, "whale max tier on own total");
        assertEq(market.pending(address(whale)), 1010 ether, "whale escrow");

        // A third account is unaffected by the whale's total.
        assertEq(market.redeem(address(small), 50 ether), 0, "small still instant (own total 100)");

        vm.expectRevert(bytes("locked"));
        market.claim(address(whale));
        vm.warp(block.timestamp + 86400);
        market.claim(address(whale));
        assertEq(token.balanceOf(address(whale)), 1010 ether, "whale claimed after delay");
        assertEq(market.pending(address(whale)), 0, "whale pending cleared");
    }
}
