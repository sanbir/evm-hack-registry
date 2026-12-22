// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardsVault.addIncentive
// stays permissionless. It resets the rate only when amountRemaining is 0. While
// inventory remains, only the stored rate is accepted; a lower or higher rate
// reverts with "rate". An opening rate below MIN_INCENTIVE_RATE reverts with "min".
// The only other change is the file's header comment, which now describes the
// patched rule; the Exploit and the sandwich it runs are byte-for-byte unchanged.
import "../patch/src/test/52870-validators-can-front-run-calls-to-addincentive-to-drain-the.sol";

// Patch verification for finding 52870 (front-run addIncentive to drain the incentive pot).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52870-validators-can-front-run-calls-to-addincentive-to-drain-the_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding52870PatchTest is Test {
    /// Same Exploit, patched vault: the 101-token pin still sets the max rate, but the
    /// victim's later deposit at rate 100 reverts, so the 100,101-token drain never happens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Incentive token = e.token();
        RewardsVault buggy = e.buggy();
        Harm harm = e.harm();
        uint256 minted = e.ATTACK_AMT() + e.VICTIM_AMT() + e.ATTACK_AMT() + e.VICTIM_AMT();

        assertEq(buggy.amountRemaining(), 0, "setup: empty vault");
        assertEq(token.balanceOf(address(e)), minted, "setup: exploit holds the deposits");

        vm.expectRevert(bytes("rate"));
        e.run();

        assertEq(buggy.amountRemaining(), 0, "vault still empty");
        assertEq(token.balanceOf(address(buggy)), 0, "no tokens entered the vault");
        assertEq(token.balanceOf(address(e)), minted, "exploit kept every token");
        assertEq(buggy.incentiveRateStored(), 0, "rate rolled back with the run");
        assertEq(harm.balanceOf(e.SINK()), 0, "no drain marked");
        assertEq(e.drained(), 0, "distributeFor never ran");

        console2.log("patched: vault remaining");
        console2.log(buggy.amountRemaining());
        console2.log("patched: harm marked");
        console2.log(harm.balanceOf(e.SINK()));
        console2.log("patched: exploit token balance");
        console2.log(token.balanceOf(address(e)));
    }

    /// A below-minimum opening deposit into an empty vault reverts and cannot
    /// freeze the rate. An honest first deposit still sets the rate. A later caller
    /// cannot raise that rate while inventory remains, and one 0.5 BGT block still
    /// pays 50. A same-rate top-up succeeds, a lower rate reverts, and a new rate
    /// can be set after the vault is empty again.
    function test_patched_addIncentiveAndDistributeStillWork() public {
        Incentive token = new Incentive();
        RewardsVault vault = new RewardsVault(address(token));
        token.mint(address(this), 200_000 ether);
        token.approve(address(vault), type(uint256).max);

        address griefer = address(0xD0D0);
        token.mint(griefer, 1);
        vm.startPrank(griefer);
        token.approve(address(vault), type(uint256).max);
        vm.expectRevert(bytes("min"));
        vault.addIncentive(1, 0);
        vm.stopPrank();
        assertEq(vault.amountRemaining(), 0, "below-min opening deposit rolled back");
        assertEq(vault.incentiveRateStored(), 0, "no rate stored");
        assertEq(token.balanceOf(griefer), 1, "griefer kept the wei");

        vault.addIncentive(100_000 ether, 100 ether);
        assertEq(vault.incentiveRateStored(), 100 ether, "opening rate stored");
        assertEq(vault.amountRemaining(), 100_000 ether, "inventory loaded");

        address later = address(0xBEEF);
        token.mint(later, 1 ether);
        vm.startPrank(later);
        token.approve(address(vault), type(uint256).max);
        vm.expectRevert(bytes("rate"));
        vault.addIncentive(1 ether, 1e36);
        vm.stopPrank();
        assertEq(vault.incentiveRateStored(), 100 ether, "later caller cannot raise the rate");
        assertEq(vault.amountRemaining(), 100_000 ether, "later deposit rolled back");
        assertEq(token.balanceOf(later), 1 ether, "later caller kept the tokens");

        uint256 paid = vault.distributeFor(0.5 ether);
        assertEq(paid, 50 ether, "fair block pays 50");
        assertEq(vault.amountRemaining(), 100_000 ether - 50 ether, "inventory after one block");
        assertEq(token.balanceOf(address(this)), 100_000 ether + 50 ether, "caller received the payout");

        vault.addIncentive(1_000 ether, 100 ether);
        assertEq(vault.incentiveRateStored(), 100 ether, "same rate keeps streaming");
        assertEq(vault.amountRemaining(), 100_000 ether - 50 ether + 1_000 ether, "top-up added");

        vm.expectRevert(bytes("rate"));
        vault.addIncentive(1_000 ether, 50 ether);
        assertEq(vault.incentiveRateStored(), 100 ether, "lower rate rejected");

        vm.expectRevert(bytes("rate"));
        vault.addIncentive(1_000 ether, 200 ether);
        assertEq(vault.incentiveRateStored(), 100 ether, "increase rejected while inventory remains");

        uint256 left = vault.amountRemaining();
        // bgtEmitted * rate / 1e18 must cover `left` without overflowing: remaining * rate
        // is well inside uint256, and the payout is then capped at remaining.
        uint256 drained = vault.distributeFor(left);
        assertEq(drained, left, "vault emptied");
        assertEq(vault.amountRemaining(), 0, "remaining is 0");

        vm.expectRevert(bytes("min"));
        vault.addIncentive(500 ether, 50 ether);
        assertEq(vault.amountRemaining(), 0, "below-min refill rolled back");

        vault.addIncentive(500 ether, 200 ether);
        assertEq(vault.incentiveRateStored(), 200 ether, "rate reset on empty vault");
        assertEq(vault.amountRemaining(), 500 ether, "refill loaded");
        assertEq(vault.distributeFor(0.5 ether), 100 ether, "payout at the new rate");
    }
}
