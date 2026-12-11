// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MyStaking.withdraw()
// requires share > 0 before it zeroes the share and decrements stakerCount, as
// Zokyo's recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/57533-user-funds-lock-in-mystaking-due-to-stakercount-manipulation.sol";

// Patch verification for finding 57533 (MyStaking stakerCount manipulation).
// The control (the attack locks the victim's stake on the original code) is the PoC's
// own test, test/57533-user-funds-lock-in-mystaking-due-to-stakercount-manipulation_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57533PatchTest is Test {
    /// Same attack, patched MyStaking: the attacker's zero-share withdraw reverts with
    /// "not staker", so stakerCount is never zeroed and the victim can still exit.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        MyStaking staking = e.staking();
        VictimStaker victim = e.victim();

        vm.expectRevert(bytes("not staker"));
        e.run();

        // The whole run was rolled back: nothing is stuck in the staking contract.
        assertEq(token.balanceOf(address(staking)), 0, "nothing locked");
        assertEq(staking.stakerCount(), 0, "no stake recorded");

        // Replay the attack step by step against the same patched contracts.
        uint256 amount = e.LOCKED();
        token.mint(address(victim), amount);
        victim.approveAndStake(token, staking, amount);
        assertEq(staking.stakerCount(), 1, "victim recorded");
        assertEq(staking.shares(address(this)), 0, "attacker has no share");

        vm.expectRevert(bytes("not staker"));
        staking.withdraw();
        assertEq(staking.stakerCount(), 1, "counter not decremented by a non-staker");

        // The victim's withdraw now succeeds and returns the full 1,000 STK.
        assertTrue(victim.tryWithdraw(staking), "victim can withdraw");
        assertEq(token.balanceOf(address(victim)), amount, "victim got 1000 STK back");
        assertEq(token.balanceOf(address(staking)), 0, "nothing stuck");
        assertEq(staking.shares(address(victim)), 0, "share cleared");
        assertEq(staking.stakerCount(), 0, "count tracks the real exit");
        console2.log("victim STK after withdraw", token.balanceOf(address(victim)));
    }

    /// Honest stakers still work: stakerCount counts distinct stakers, top-ups do not
    /// double count, each staker withdraws exactly their share, and a second withdraw
    /// by the same (now share-less) address is rejected instead of decrementing again.
    function test_patched_stakeAndWithdrawStillWork() public {
        MiniToken token = new MiniToken();
        MyStaking staking = new MyStaking(token);
        VictimStaker a = new VictimStaker();
        VictimStaker b = new VictimStaker();
        token.mint(address(a), 300 ether);
        token.mint(address(b), 500 ether);

        a.approveAndStake(token, staking, 100 ether);
        a.approveAndStake(token, staking, 200 ether); // top-up: still one staker
        b.approveAndStake(token, staking, 500 ether);
        assertEq(staking.stakerCount(), 2, "two distinct stakers");
        assertEq(staking.shares(address(a)), 300 ether, "a share");
        assertEq(token.balanceOf(address(staking)), 800 ether, "pool");

        assertTrue(a.tryWithdraw(staking), "a withdraws");
        assertEq(token.balanceOf(address(a)), 300 ether, "a got its 300");
        assertEq(staking.stakerCount(), 1, "one staker left");

        // a has no share any more: a repeat withdraw cannot decrement the counter again.
        assertFalse(a.tryWithdraw(staking), "repeat withdraw rejected");
        assertEq(staking.stakerCount(), 1, "counter unchanged");

        assertTrue(b.tryWithdraw(staking), "b withdraws");
        assertEq(token.balanceOf(address(b)), 500 ether, "b got its 500");
        assertEq(staking.stakerCount(), 0, "all exited");
        assertEq(token.balanceOf(address(staking)), 0, "pool empty");

        // Re-staking after a full exit counts the staker again.
        token.mint(address(a), 1 ether);
        a.approveAndStake(token, staking, 1 ether);
        assertEq(staking.stakerCount(), 1, "re-stake counted");
    }
}
