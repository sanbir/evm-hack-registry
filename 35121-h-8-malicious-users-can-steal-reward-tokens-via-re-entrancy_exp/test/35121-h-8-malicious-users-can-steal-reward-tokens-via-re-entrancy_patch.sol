// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Rewarder.claim() carries a
// nonReentrant guard, the fix Notional shipped for Sherlock 2024-06 leveraged-vaults #64
// (commit 610b190: claimAccountRewards / claimRewardTokens became nonReentrant).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy.sol";

/// An honest reward receiver: takes the callback and does nothing else.
contract HonestReceiver is IRewardReceiver {
    uint256 public callbacks;

    function onReward() external {
        callbacks++;
    }
}

// Patch verification for AuditVault finding 35121 (reward claim reentrancy pays twice).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35121-h-8-malicious-users-can-steal-reward-tokens-via-re-entrancy_exp.sol.
//
// Run offline: forge test --offline -vv
contract RewardReentrancyPatchTest is Test {
    /// Same attack, patched Rewarder: the re-entrant claim() from the callback hits the
    /// lock and reverts, which unwinds the outer claim too. No reward is paid at all.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Rewarder rewarder = exploit.rewarder();
        assertEq(rewarder.payouts(), 0, "setup: nothing paid");

        vm.expectRevert(bytes("ReentrancyGuard: reentrant call"));
        exploit.run();

        // The double payout never happens: nothing is paid and the claim is still open.
        assertEq(rewarder.payouts(), 0, "no reward paid");
        assertFalse(rewarder.claimed(), "claim not consumed");
        assertFalse(exploit.harmed(), "no double payout recorded");
        assertEq(exploit.callbacks(), 0, "callback rolled back");
    }

    /// The patched claim() still serves an honest receiver: it pays the reward exactly
    /// once, releases the lock, and a second claim is refused by the existing check.
    function test_patched_honestClaimPaysOnce() public {
        Rewarder rewarder = new Rewarder();
        HonestReceiver receiver = new HonestReceiver();

        rewarder.claim(address(receiver));
        assertEq(rewarder.payouts(), 100, "reward paid once");
        assertTrue(rewarder.claimed(), "claim recorded");
        assertEq(receiver.callbacks(), 1, "callback fired once");

        // The lock was released: the second call reaches the ordinary "claimed" check.
        vm.expectRevert(bytes("claimed"));
        rewarder.claim(address(receiver));
        assertEq(rewarder.payouts(), 100, "still paid once");
    }
}
