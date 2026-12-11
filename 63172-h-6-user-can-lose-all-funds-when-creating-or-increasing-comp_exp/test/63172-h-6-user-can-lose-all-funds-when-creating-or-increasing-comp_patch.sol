// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CompoundSegment mints and
// burns shares against virtual shares (2^32 - 1) and virtual liquidity (1), the
// accounting Ammplify shipped in LiqWalker (AmmplifyPublic commit 7d2f5fa). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/63172-h-6-user-can-lose-all-funds-when-creating-or-increasing-comp.sol";

// Patch verification for finding 63172 (Ammplify H-6, first-deposit share inflation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63172-h-6-user-can-lose-all-funds-when-creating-or-increasing-comp_exp.sol.
//
// Run offline: forge test --offline -vv
contract AmmplifyFirstDepositPatchTest is Test {
    address constant ATTACKER = address(0xA11CE);
    address constant VICTIM = address(0xB0B);

    /// Same attack, patched segment: the victim's 300e18 deposit mints billions of shares
    /// instead of 0, so the run's own check `victimShares == 0` reverts and nothing moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        CompoundSegment vault = e.vault();

        vm.expectRevert(bytes("victim should get 0 shares"));
        e.run();

        // The whole run is rolled back: no deposit is lost, nothing is redeemed.
        assertEq(token.balanceOf(address(vault)), 0, "vault holds nothing");
        assertEq(token.balanceOf(ATTACKER), 0, "attacker redeemed nothing");
        assertEq(vault.sharesOf(VICTIM), 0, "no victim position left behind");
        assertEq(e.attackerRedeem(), 0, "no attacker redeem recorded");
        assertEq(e.victimLoss(), 0, "no victim loss recorded");
    }

    /// The same inflation steps, played without the run's asserts: the victim keeps almost
    /// all of the 300e18 deposit and the attacker loses most of what it donated.
    function test_patched_inflationStepsLeaveVictimWhole() public {
        MockToken token = new MockToken();
        CompoundSegment vault = new CompoundSegment(token);
        token.mint(address(this), 10_000e18);
        token.approve(address(vault), type(uint256).max);

        uint256 spent;
        vault.deposit(ATTACKER, 1e6);
        spent += 1e6;
        vault.donate(1e18);
        spent += 1e18;
        vault.shrinkToShares(ATTACKER, 1);
        uint256 shrinkOut = token.balanceOf(ATTACKER);
        emit log_named_uint("attacker shrink out", shrinkOut);
        assertEq(vault.sharesOf(ATTACKER), 1, "attacker left with 1 share");
        vault.donate(300e18 + 1);
        spent += 300e18 + 1;

        vault.deposit(VICTIM, 300e18);
        uint256 victimShares = vault.sharesOf(VICTIM);
        emit log_named_uint("victim shares", victimShares);
        assertGt(victimShares, 4e9, "victim minted billions of shares, not 0");

        uint256 victimOut = vault.redeemAll(VICTIM);
        uint256 attackerOut = vault.redeemAll(ATTACKER);
        emit log_named_uint("victim redeemed", victimOut);
        emit log_named_uint("attacker shrink + redeem", shrinkOut + attackerOut);
        emit log_named_uint("attacker spent", spent);

        assertGe(victimOut, 299.5e18, "victim gets back >= 99.8% of the deposit");
        assertLt(attackerOut, 1e12, "attacker's last share is worth dust");
        assertLt(shrinkOut + attackerOut, spent / 2, "attacker loses over half of what it put in");
    }

    /// Honest users: deposits and redemptions stay pro-rata, and yield added to the
    /// segment (a donation stands in for compounded fees) is shared by share count.
    function test_patched_depositAndRedeemProRata() public {
        MockToken token = new MockToken();
        CompoundSegment vault = new CompoundSegment(token);
        address alice = address(0xA1);
        address bob = address(0xB2);
        token.mint(address(this), 1_000e18);
        token.approve(address(vault), type(uint256).max);

        vault.deposit(alice, 100e18);
        vault.deposit(bob, 200e18);
        assertApproxEqRel(vault.sharesOf(bob), 2 * vault.sharesOf(alice), 1e9, "bob has 2x alice's shares");

        vault.donate(30e18); // 10% yield
        uint256 aliceOut = vault.redeemAll(alice);
        uint256 bobOut = vault.redeemAll(bob);
        emit log_named_uint("alice redeemed", aliceOut);
        emit log_named_uint("bob redeemed", bobOut);
        assertApproxEqAbs(aliceOut, 110e18, 1e12, "alice: 100 + 10% yield");
        assertApproxEqAbs(bobOut, 220e18, 1e12, "bob: 200 + 10% yield");
        assertEq(token.balanceOf(alice), aliceOut, "alice paid");
        assertEq(token.balanceOf(bob), bobOut, "bob paid");
        assertLe(vault.totalLiq(), 1e12, "only virtual-share dust stays in the segment");
        assertEq(vault.totalShares(), 0, "all shares burned");
    }
}
