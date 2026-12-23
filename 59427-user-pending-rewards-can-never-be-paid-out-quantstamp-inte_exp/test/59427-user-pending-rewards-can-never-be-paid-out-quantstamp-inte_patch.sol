// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakedINTX.claim() reads, zeroes
// and pays pendingRewards[msg.sender] instead of pendingRewards[_owner] read while _owner is
// still address(0), the fix IntentX shipped in intentx-SmartContracts commit 31182ab.
// The Exploit runs the same attack; only its loss measure changes, to pendingBefore - pendingAfter
// - received (equal to the original measure on the vulnerable code, where received is 0).
import "../patch/src/test/59427-user-pending-rewards-can-never-be-paid-out-quantstamp-inte.sol";

// Patch verification for finding 59427 (Quantstamp / IntentX: user pending rewards can never
// be paid out). The control (the pending balance is wiped unpaid on the original code) is the
// PoC's own test, test/59427-user-pending-rewards-can-never-be-paid-out-quantstamp-inte_exp.sol.
//
// Run offline: forge test --offline -vv
contract PendingRewardsPatchTest is Test {
    uint256 internal constant PENDING = 1_000 ether;
    uint256 internal constant TOKEN_ID = 7;

    /// Same attack, patched StakedINTX: claim() pays the staker the full 1,000 pending
    /// rewards before zeroing them; nothing is stranded in the staking contract.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        MiniToken rewardToken = e.rewardToken();
        StakedINTX staking = e.staking();

        assertEq(e.pendingBefore(), PENDING, "precondition: staker had 1,000 pending rewards");
        assertEq(e.pendingAfter(), 0, "pending zeroed by the claim");
        // The harm does not happen: the zeroed balance was paid out, not lost.
        assertEq(e.received(), PENDING, "staker receives the full 1,000");
        assertEq(rewardToken.balanceOf(address(e)), PENDING, "reward tokens are in the staker's wallet");
        assertEq(rewardToken.balanceOf(address(staking)), 0, "nothing stranded in the staking contract");
        emit log_named_decimal_uint("received by the staker", e.received(), 18);
        // run() mints pendingBefore - pendingAfter - received to the loss marker: 0 here.
        assertEq(e.lost(), 0, "no pending rewards lost");
        assertEq(e.lossMarker().balanceOf(0x000000000000000000000000000000000000D00d), 0, "loss marker reads 0");
    }

    /// Pending rewards and per-token rewards are both paid, and a second claim pays only the
    /// per-token rewards (the pending balance is not paid twice).
    function test_patched_claimPaysPendingPlusTokenRewards() public {
        MiniToken rewardToken = new MiniToken("INTX");
        StakedINTX staking = new StakedINTX(rewardToken);
        rewardToken.mint(address(staking), 2_000 ether);
        staking.setPendingRewards(address(this), PENDING);
        staking.setTokenRewards(TOKEN_ID, 250 ether);

        uint256 out = staking.claim(TOKEN_ID);
        assertEq(out, 1_250 ether, "pending + token rewards");
        assertEq(rewardToken.balanceOf(address(this)), 1_250 ether, "paid to the caller");
        assertEq(staking.pendingRewards(address(this)), 0, "pending settled");

        out = staking.claim(TOKEN_ID);
        assertEq(out, 250 ether, "second claim: token rewards only, pending not paid twice");
        assertEq(rewardToken.balanceOf(address(staking)), 500 ether, "contract keeps the rest");
    }

    /// One staker's claim does not touch another staker's pending balance.
    function test_patched_claimLeavesOtherStakersPending() public {
        MiniToken rewardToken = new MiniToken("INTX");
        StakedINTX staking = new StakedINTX(rewardToken);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        rewardToken.mint(address(staking), 3_000 ether);
        staking.setPendingRewards(alice, PENDING);
        staking.setPendingRewards(bob, 2 * PENDING);

        vm.prank(alice);
        staking.claim(TOKEN_ID);
        assertEq(rewardToken.balanceOf(alice), PENDING, "alice paid her 1,000");
        assertEq(staking.pendingRewards(bob), 2 * PENDING, "bob's pending untouched");

        vm.prank(bob);
        staking.claim(TOKEN_ID);
        assertEq(rewardToken.balanceOf(bob), 2 * PENDING, "bob paid his 2,000");
        assertEq(rewardToken.balanceOf(address(staking)), 0, "all pending paid out");
    }
}
