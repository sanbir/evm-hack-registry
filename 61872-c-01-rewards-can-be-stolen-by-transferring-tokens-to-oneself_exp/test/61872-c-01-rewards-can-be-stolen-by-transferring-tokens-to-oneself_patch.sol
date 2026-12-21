// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Staking._update
// checkpoints the sender and receiver only when `_from != _to`, as the deployed
// ResolvStakingV2 does. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/61872-c-01-rewards-can-be-stolen-by-transferring-tokens-to-oneself.sol";

// Patch verification for finding 61872 (self-transfer inflates effective balance).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61872-c-01-rewards-can-be-stolen-by-transferring-tokens-to-oneself_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61872PatchTest is Test {
    /// Same attack, patched Staking: the self-transfer skips checkpoints, so the
    /// attacker's effective balance is not the whole supply and run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Staking staking = e.staking();
        Token reward = e.reward();
        Staker victim = e.victim();

        vm.expectRevert(bytes("effective balance is not the whole supply"));
        e.run();

        // run() rolled back: no deposit, no reward mint, no claim.
        assertEq(reward.balanceOf(address(this)), 0, "attacker kept no rewards");
        assertEq(e.profit(), 0, "profit unset");
        assertEq(e.victimReward(), 0, "victim claim rolled back");
        assertEq(staking.totalEffectiveSupply(), 0, "deposits rolled back");
        assertEq(reward.balanceOf(address(staking)), 0, "reward pot rolled back");
        assertEq(staking.effectiveOf(address(e)), 0, "attacker weight rolled back");
        assertEq(staking.effectiveOf(address(victim)), 0, "victim weight rolled back");
    }

    /// Honest users still deposit, a transfer to another address still moves
    /// weight, a self-transfer leaves weights unchanged, and a 140 pot splits 70/70.
    function test_patched_selfTransferKeepsWeightsAndSplit() public {
        Token reward = new Token("REWARD");
        Staking staking = new Staking(reward);
        Staker alice = new Staker();
        Staker bob = new Staker();

        alice.deposit(staking, 100 ether);
        bob.deposit(staking, 100 ether);
        assertEq(staking.effectiveOf(address(alice)), 100 ether, "alice weight");
        assertEq(staking.effectiveOf(address(bob)), 100 ether, "bob weight");
        assertEq(staking.totalEffectiveSupply(), 200 ether, "total after deposits");

        vm.prank(address(alice));
        staking.transfer(address(alice), 100 ether);
        assertEq(staking.balanceOf(address(alice)), 100 ether, "self-transfer keeps balance");
        assertEq(staking.effectiveOf(address(alice)), 100 ether, "self-transfer keeps weight");
        assertEq(staking.totalEffectiveSupply(), 200 ether, "self-transfer keeps total");

        reward.mint(address(staking), 140 ether);
        staking.notifyReward(140 ether);
        uint256 alicePay = staking.claim(address(alice));
        uint256 bobPay = staking.claim(address(bob));
        assertEq(alicePay, 70 ether, "alice fair share");
        assertEq(bobPay, 70 ether, "bob fair share");
        assertEq(reward.balanceOf(address(alice)), 70 ether, "alice received 70");
        assertEq(reward.balanceOf(address(bob)), 70 ether, "bob received 70");
        console2.log("alice claim", alicePay);
        console2.log("bob claim", bobPay);

        // A transfer to a different address still checkpoints both sides.
        Staker carol = new Staker();
        vm.prank(address(alice));
        staking.transfer(address(carol), 40 ether);
        assertEq(staking.balanceOf(address(alice)), 60 ether, "alice balance after send");
        assertEq(staking.balanceOf(address(carol)), 40 ether, "carol received stake");
        assertEq(staking.effectiveOf(address(alice)), 60 ether, "alice weight after send");
        assertEq(staking.effectiveOf(address(carol)), 40 ether, "carol weight after receive");
        assertEq(staking.totalEffectiveSupply(), 200 ether, "total unchanged by transfer");
    }
}
