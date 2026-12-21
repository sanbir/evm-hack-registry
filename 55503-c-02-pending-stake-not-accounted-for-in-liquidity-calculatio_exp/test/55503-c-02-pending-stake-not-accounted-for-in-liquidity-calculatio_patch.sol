// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Staking tracks pending
// stakes and excludes them from liquidity math, as Pashov C-02 recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/55503-c-02-pending-stake-not-accounted-for-in-liquidity-calculatio.sol";

// Patch verification for finding 55503 (pending stake counted as liquidity).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55503-c-02-pending-stake-not-accounted-for-in-liquidity-calculatio_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55503PatchTest is Test {
    uint256 internal constant STAKE = 100 ether;

    /// Same attack, patched Staking: Bob's unstake is paid from the 100 that backs
    /// his shares, Alice later redeems 100, and run() reverts on its 200-payout check.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        Staking staking = e.staking();
        Staker alice = e.alice();

        vm.expectRevert(bytes("bob did not drain the pending stake"));
        e.run();

        // The run was rolled back: no tokens moved, no profit booked.
        assertEq(token.balanceOf(address(staking)), 0, "pool untouched after revert");
        assertEq(token.balanceOf(address(e)), 0, "bob holds nothing after revert");
        assertEq(token.balanceOf(address(alice)), 0, "alice holds nothing after revert");
        assertEq(e.profit(), 0, "no profit recorded");
        assertEq(e.bobReceived(), 0, "bob received nothing");
        assertEq(e.aliceRedeemed(), 0, "alice redeemed nothing");

        // Replay the same sequence without the exploit's buggy-value requires.
        token.mint(address(this), STAKE);
        token.approve(address(staking), type(uint256).max);
        staking.requestStake(address(token), STAKE);
        staking.finalizeStake(address(token));
        staking.requestUnstake(address(token), STAKE);

        token.mint(address(alice), STAKE);
        alice.approve(IERC20(address(token)), address(staking));
        alice.requestStake(staking, address(token), STAKE);
        assertEq(token.balanceOf(address(staking)), 2 * STAKE, "pool holds both deposits");
        assertEq(staking.pendingStakes(address(token)), STAKE, "alice's 100 is pending");
        assertEq(staking.totalOwed(address(token)), STAKE, "available liquidity excludes pending");

        uint256 bobBefore = token.balanceOf(address(this));
        staking.finalizeUnstake(address(token));
        uint256 bobReceived = token.balanceOf(address(this)) - bobBefore;
        assertEq(bobReceived, STAKE, "bob paid his own 100, not the inflated 200");
        assertEq(token.balanceOf(address(staking)), STAKE, "alice's pending 100 remains");

        alice.finalizeStake(staking, address(token));
        alice.requestUnstake(staking, address(token), STAKE);
        uint256 aliceBefore = token.balanceOf(address(alice));
        alice.finalizeUnstake(staking, address(token));
        uint256 aliceRedeemed = token.balanceOf(address(alice)) - aliceBefore;
        assertEq(aliceRedeemed, STAKE, "alice recovers her deposit");
        assertEq(token.balanceOf(address(staking)), 0, "pool empty after both exits");
    }

    /// Honest users can still request, finalize, and unstake, and a pending
    /// deposit does not change the shares minted for a later finalized stake
    /// once that pending amount is excluded from the share price.
    function test_patched_stakeAndUnstakeStillWork() public {
        MiniToken token = new MiniToken();
        Staking staking = new Staking();
        Staker alice = new Staker();

        token.mint(address(this), STAKE);
        token.approve(address(staking), type(uint256).max);
        staking.requestStake(address(token), STAKE);
        assertEq(staking.pendingStakes(address(token)), STAKE, "pending after request");
        staking.finalizeStake(address(token));
        assertEq(staking.pendingStakes(address(token)), 0, "pending cleared on finalize");
        assertEq(staking.shares(address(this)), STAKE, "first staker minted 1:1");
        assertEq(staking.totalShares(), STAKE, "totalShares");
        assertEq(staking.totalOwed(address(token)), STAKE, "owed equals pool");

        token.mint(address(alice), STAKE);
        alice.approve(IERC20(address(token)), address(staking));
        alice.requestStake(staking, address(token), STAKE);
        assertEq(staking.totalOwed(address(token)), STAKE, "pending excluded from owed");
        alice.finalizeStake(staking, address(token));
        assertEq(staking.shares(address(alice)), STAKE, "second staker minted 1:1");
        assertEq(staking.totalShares(), 2 * STAKE, "two stakers");
        assertEq(staking.totalOwed(address(token)), 2 * STAKE, "both deposits count");

        staking.requestUnstake(address(token), STAKE);
        uint256 before = token.balanceOf(address(this));
        staking.finalizeUnstake(address(token));
        assertEq(token.balanceOf(address(this)) - before, STAKE, "honest unstake pays 100");
        assertEq(staking.totalShares(), STAKE, "alice's shares remain");
        assertEq(token.balanceOf(address(staking)), STAKE, "alice's tokens remain");
        assertEq(staking.totalOwed(address(token)), STAKE, "owed matches remaining pool");
    }
}
