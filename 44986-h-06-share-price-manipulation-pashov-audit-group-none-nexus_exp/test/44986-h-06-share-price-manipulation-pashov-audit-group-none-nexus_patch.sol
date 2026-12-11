// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DepositETH._updateSharePrice
// keeps sharePrice at BASE_POINT while nETHMinted is 0, so a reward booked before the
// first share mint can no longer store a price of 0. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/44986-h-06-share-price-manipulation-pashov-audit-group-none-nexus.sol";

// Patch verification for finding 44986 (Pashov Nexus H-06, donation zeroes the share price).
// The control (the deposit is trapped on the original code) is the PoC's own test,
// test/44986-h-06-share-price-manipulation-pashov-audit-group-none-nexus_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44986PatchTest is Test {
    /// Same run, patched vault: the 100 wei donation leaves the price at 1e18, so the
    /// exploit's check that it zeroed the price fails. Replaying the same steps by hand
    /// shows the victim gets full shares and withdraws the 100 stETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        LidoStrategy strategy = e.strategy();
        DepositETH vault = e.vault();
        Victim victim = e.victim();

        vm.expectRevert(bytes("price"));
        e.run();

        // Same steps, one by one, so the effect on the victim can be asserted.
        token.mint(address(this), 100);
        token.transfer(address(strategy), 100);
        vault.updateRewards();
        assertEq(vault.rewardsClaimed(), 100, "the donation is still booked as a reward");
        assertEq(vault.sharePrice(), 1e18, "price stays at BASE_POINT while no shares exist");

        token.mint(address(victim), 100 ether);
        victim.deposit(vault, token, 100 ether);
        assertEq(vault.shares(address(victim)), 100 ether, "victim gets full shares");
        assertEq(vault.nETHMinted(), 100 ether, "supply minted");

        assertTrue(victim.tryWithdraw(vault, 100 ether), "withdraw succeeds");
        assertEq(token.balanceOf(address(victim)), 100 ether + 100, "victim recovers the deposit (plus the donation)");
        assertEq(token.balanceOf(address(strategy)), 0, "nothing stuck in the strategy");
        assertEq(vault.shares(address(victim)), 0, "shares burned");
    }

    /// Normal vault flow on the patched code: first deposit at 1:1, a real reward lowers
    /// the share price, a second depositor gets fewer shares, both withdraw their value.
    function test_patched_depositRewardWithdrawStillWork() public {
        Token token = new Token();
        LidoStrategy strategy = new LidoStrategy(address(token));
        DepositETH vault = new DepositETH(strategy, token);
        Victim alice = new Victim();
        Victim bob = new Victim();

        // Empty vault: updateRewards keeps the initial price.
        vault.updateRewards();
        assertEq(vault.sharePrice(), 1e18, "empty vault price");

        token.mint(address(alice), 100 ether);
        alice.deposit(vault, token, 100 ether);
        assertEq(vault.shares(address(alice)), 100 ether, "alice 1:1 shares");

        // 10 stETH of staking rewards accrue to the strategy.
        token.mint(address(strategy), 10 ether);
        vault.updateRewards();
        assertEq(vault.rewardsClaimed(), 10 ether, "reward booked");
        // 100e18 shares over 110e18 assets.
        assertEq(vault.sharePrice(), uint256(100 ether) * 1e18 / 110 ether, "price reflects the reward");

        token.mint(address(bob), 110 ether);
        bob.deposit(vault, token, 110 ether);
        uint256 bobShares = vault.shares(address(bob));
        assertApproxEqAbs(bobShares, 100 ether, 1e3, "bob gets ~100e18 shares for 110 stETH");

        assertTrue(alice.tryWithdraw(vault, 100 ether), "alice withdraws");
        assertApproxEqAbs(token.balanceOf(address(alice)), 110 ether, 1e3, "alice gets deposit + reward");
        assertTrue(bob.tryWithdraw(vault, bobShares), "bob withdraws");
        assertApproxEqAbs(token.balanceOf(address(bob)), 110 ether, 1e3, "bob gets his deposit back");
        assertLe(token.balanceOf(address(strategy)), 1e3, "strategy emptied up to rounding dust");
    }
}
