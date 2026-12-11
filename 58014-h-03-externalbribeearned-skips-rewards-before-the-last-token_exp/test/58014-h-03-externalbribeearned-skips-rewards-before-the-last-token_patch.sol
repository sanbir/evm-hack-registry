// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ExternalBribe.earned runs its
// checkpoint loop through _endIndex (i <= _endIndex) instead of stopping at _endIndex - 1,
// as Pashov's H-03 recommendation asks. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/58014-h-03-externalbribeearned-skips-rewards-before-the-last-token.sol";

// Patch verification for finding 58014 (ExternalBribe.earned skips the checkpoint before
// the last). The control (the skip happens on the original code) is the PoC's own test,
// test/58014-h-03-externalbribeearned-skips-rewards-before-the-last-token_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58014PatchTest is Test {
    uint256 internal constant TOKEN_ID = 1;

    /// Same run, patched bribe: earned() returns the 100 RWD of the closed epoch, so the
    /// exploit's check that the voter got 0 fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        vm.warp(30 days);
        Exploit e = new Exploit();
        ExternalBribe bribe = e.bribe();
        Token reward = e.reward();

        vm.expectRevert(bytes("earned was not 0"));
        e.run();

        // Rolled back: no reward was stranded in the bribe.
        assertEq(e.got(), 0, "nothing recorded");
        assertEq(reward.balanceOf(address(bribe)), 0, "nothing stranded");

        // The same state the exploit builds, written directly: the voter is now paid.
        uint256 epochNow = bribe.bribeStart(block.timestamp);
        uint256 prevEpoch = epochNow - bribe.DURATION();
        bribe.writeBalance(TOKEN_ID, prevEpoch, 100 ether);
        bribe.writeBalance(TOKEN_ID, epochNow, 100 ether);
        bribe.writeSupply(epochNow, 100 ether);
        bribe.notify(address(reward), prevEpoch, 100 ether);
        reward.mint(address(bribe), 100 ether);

        uint256 got = bribe.earned(address(reward), TOKEN_ID);
        assertEq(got, 100 ether, "earned is the 100 RWD of the closed epoch");
        uint256 paid = bribe.getReward(address(reward), TOKEN_ID);
        assertEq(paid, 100 ether, "claim pays 100 RWD");
        assertEq(reward.balanceOf(address(this)), 100 ether, "voter received 100 RWD");
        assertEq(reward.balanceOf(address(bribe)), 0, "nothing stays in the bribe");
        assertEq(bribe.earned(address(reward), TOKEN_ID), 0, "no double claim");
        console2.log("patched earned (wei)");
        console2.log(got);
    }

    /// Same skip at the Playground's other timestamp: also fixed.
    function test_patched_exploitBlockedAtPlaygroundTimestamp() public {
        vm.warp(1_784_893_842);
        Exploit e = new Exploit();
        vm.expectRevert(bytes("earned was not 0"));
        e.run();
        assertEq(e.reward().balanceOf(address(e.bribe())), 0, "nothing stranded");
    }

    /// Honest flow over three epochs: the patched earned() pays each closed epoch exactly
    /// once, never pays the open epoch, and does not double count the last checkpoint.
    function test_patched_rewardsPaidOncePerClosedEpoch() public {
        Token reward = new Token();
        ExternalBribe bribe = new ExternalBribe(reward);
        uint256 week = bribe.DURATION();
        uint256 e0 = 10 * week;

        // Epoch e0: deposit 100 votes; supply 200 (another voter holds the other half).
        bribe.writeBalance(TOKEN_ID, e0, 100 ether);
        bribe.writeSupply(e0, 200 ether);
        bribe.notify(address(reward), e0, 100 ether);
        reward.mint(address(bribe), 100 ether);

        // During e0 nothing is earned yet: the epoch has not ended.
        vm.warp(e0 + 1 days);
        assertEq(bribe.earned(address(reward), TOKEN_ID), 0, "open epoch pays nothing");

        // Epoch e0 + 1 week: withdraw and redeposit (new checkpoint), same 100 votes.
        bribe.writeBalance(TOKEN_ID, e0 + week, 100 ether);
        bribe.writeSupply(e0 + week, 200 ether);
        bribe.notify(address(reward), e0 + week, 60 ether);
        reward.mint(address(bribe), 60 ether);

        // Mid second epoch: the first, closed epoch is owed 100 * 100 / 200 = 50.
        vm.warp(e0 + week + 1 days);
        assertEq(bribe.earned(address(reward), TOKEN_ID), 50 ether, "closed epoch share");

        // After the second epoch: 50 + 100 * 60 / 200 = 80 in total.
        vm.warp(e0 + 2 * week + 1 days);
        assertEq(bribe.earned(address(reward), TOKEN_ID), 80 ether, "both closed epochs");

        uint256 paid = bribe.getReward(address(reward), TOKEN_ID);
        assertEq(paid, 80 ether, "claim pays 80");
        assertEq(reward.balanceOf(address(this)), 80 ether, "voter received 80");
        assertEq(reward.balanceOf(address(bribe)), 80 ether, "other voter's half stays");
        assertEq(bribe.earned(address(reward), TOKEN_ID), 0, "nothing left to claim");
    }
}
