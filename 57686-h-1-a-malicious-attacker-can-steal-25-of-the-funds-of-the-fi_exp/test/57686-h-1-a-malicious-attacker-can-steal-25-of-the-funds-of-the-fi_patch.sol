// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenizedStrategy.deposit()
// burns MIN_DEAD_SHARES (1000) on the first deposit, which must therefore mint more than
// 1000 shares. That is the burned seed deposit the audit recommends, done inside the
// vault. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/57686-h-1-a-malicious-attacker-can-steal-25-of-the-funds-of-the-fi.sol";

// Patch verification for finding 57686 (Yearn yBOLD H-1, first-depositor share inflation).
// The control (the attack steals ~25% on the original code) is the PoC's own test,
// test/57686-h-1-a-malicious-attacker-can-steal-25-of-the-funds-of-the-fi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57686PatchTest is Test {
    uint256 internal constant USER_DEPOSIT = 1e23;

    /// Same attack, patched vault: the attacker's 1 wei first deposit reverts, so the
    /// whole run is rolled back and both parties keep their BOLD.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 asset = e.asset();
        TokenizedStrategy strategy = e.strategy();
        address attacker = address(e.attacker());
        address user = address(e.user());

        vm.expectRevert(bytes("MIN_FIRST_DEPOSIT"));
        e.run();

        assertEq(asset.balanceOf(attacker), 1 + USER_DEPOSIT / 2 + 1, "attacker keeps only its own capital");
        assertEq(asset.balanceOf(user), USER_DEPOSIT, "victim keeps its 1e23");
        assertEq(strategy.totalSupply(), 0, "no shares minted");
        assertEq(asset.balanceOf(address(strategy)), 0, "nothing deposited");
        assertEq(e.attackerProfit(), 0, "no profit recorded");
    }

    /// The attack with a first deposit that passes the check (1001 wei -> 1 share + 1000
    /// burned) and the same USER_DEPOSIT/2 donation: the burned shares own 1000/1001 of the
    /// donation, the victim still gets 2001 shares, and the attacker loses almost all of it.
    function test_patched_inflationWithValidFirstDepositLoses() public {
        MockERC20 asset = new MockERC20();
        TokenizedStrategy strategy = new TokenizedStrategy(asset);
        Actor attacker = new Actor(strategy, asset);
        Actor user = new Actor(strategy, asset);
        asset.mint(address(attacker), 1001 + USER_DEPOSIT / 2);
        asset.mint(address(user), USER_DEPOSIT);
        uint256 attackerBefore = asset.balanceOf(address(attacker));

        attacker.doDeposit(1001);
        assertEq(strategy.balanceOf(address(attacker)), 1, "attacker 1 share");
        assertEq(strategy.totalSupply(), 1001, "1000 burned shares in the supply");

        attacker.doDonate(USER_DEPOSIT / 2);
        strategy.report();
        assertEq(strategy.totalAssets(), 1001 + USER_DEPOSIT / 2, "inflated ta");

        user.doDeposit(USER_DEPOSIT);
        uint256 userShares = strategy.balanceOf(address(user));
        assertEq(userShares, 2001, "victim gets 2001 shares, not 1");

        attacker.doRedeemAll();
        user.doRedeemAll();
        uint256 attackerAfter = asset.balanceOf(address(attacker));
        uint256 userAfter = asset.balanceOf(address(user));
        console2.log("attacker loss", attackerBefore - attackerAfter);
        console2.log("victim loss", USER_DEPOSIT - userAfter);

        assertLt(attackerAfter, attackerBefore - USER_DEPOSIT / 2 + 1e20, "attacker loses ~the whole donation");
        assertLt(USER_DEPOSIT - userAfter, USER_DEPOSIT / 1000, "victim loses < 0.1% (rounding)");
    }

    /// The vault still works for honest users: the first deposit gets assets - 1000 shares,
    /// later deposits are priced fairly, and redeem / withdraw return the right amounts.
    function test_patched_depositsAndWithdrawalsStillWork() public {
        MockERC20 asset = new MockERC20();
        TokenizedStrategy strategy = new TokenizedStrategy(asset);
        Actor alice = new Actor(strategy, asset);
        Actor bob = new Actor(strategy, asset);
        asset.mint(address(alice), 10e18);
        asset.mint(address(bob), 5e18);

        // A tiny first deposit is refused, it could not cover the burned shares.
        vm.expectRevert(bytes("MIN_FIRST_DEPOSIT"));
        alice.doDeposit(1000);

        alice.doDeposit(10e18);
        assertEq(strategy.balanceOf(address(alice)), 10e18 - 1000, "first depositor: assets - 1000");
        assertEq(strategy.totalSupply(), 10e18, "supply includes the burned shares");
        assertEq(strategy.totalAssets(), 10e18, "assets");

        bob.doDeposit(5e18);
        assertEq(strategy.balanceOf(address(bob)), 5e18, "second depositor priced 1:1");

        // Profit is shared pro rata.
        asset.mint(address(strategy), 3e18);
        strategy.report();
        assertEq(strategy.totalAssets(), 18e18, "profit reported");

        bob.doWithdraw(1e18);
        assertEq(asset.balanceOf(address(bob)), 1e18, "withdraw pays exact assets");

        uint256 bobOut = bob.doRedeemAll();
        uint256 aliceOut = alice.doRedeemAll();
        assertApproxEqAbs(bobOut + 1e18, 6e18, 2, "bob: 5e18 + 1/3 of the profit");
        assertApproxEqAbs(aliceOut, 12e18 - 1200, 2, "alice: 10e18 + 2/3 of profit, minus the burned 1000 shares' value");
        assertEq(strategy.balanceOf(address(alice)) + strategy.balanceOf(address(bob)), 0, "all user shares redeemed");
        assertEq(strategy.totalSupply(), 1000, "only the burned shares remain");
    }
}
