// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Arkouda.claimReward
// requires rewardGenerationStartTime != 0 before the timestamp comparison.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/56419-user-can-claim-rewards-before-the-start-zokyo-none-cwbc-mark.sol";

// Patch verification for finding 56419 (claimReward mints before rewards start).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56419-user-can-claim-rewards-before-the-start-zokyo-none-cwbc-mark_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56419PatchTest is Test {
    uint256 internal constant WHEN = 1 + 10 days;
    address internal constant HOLDER = 0x1111111111111111111111111111111111111111;

    function setUp() public {
        vm.warp(WHEN);
    }

    /// Same attack, patched Arkouda: claimReward reverts because the start time
    /// is still 0, so the holder receives no ARK.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("not started"));
        e.run();

        assertEq(e.minted(), 0, "nothing recorded as minted");
        assertEq(address(e.arkouda()), address(0), "deploy rolled back with the revert");
        assertFalse(e.stillNotStarted(), "run state rolled back");

        // Same claim the exploit makes, on a live patched instance: no mint.
        Arkouda a = new Arkouda();
        a.mintNft(address(this), 1, 1);
        assertEq(a.rewardGenerationStartTime(), 0, "never started");
        vm.expectRevert(bytes("not started"));
        a.claimReward(1);
        assertEq(a.balanceOf(address(this)), 0, "holder minted 0");
        assertEq(a.totalSupply(), 0, "supply stays 0");
        assertEq(a.lastReward(), 0, "no reward computed");
        assertEq(a.balanceOf(HOLDER), 0, "holder EOA empty");
    }

    /// After startRewardGeneration, a holder who has held for 10 days still
    /// claims 10 * BASE_REWARD, and those tokens can be transferred.
    function test_patched_claimAfterStartMintsHeldDays() public {
        Arkouda a = new Arkouda();
        a.mintNft(address(this), 1, 1);
        a.startRewardGeneration();
        assertEq(a.rewardGenerationStartTime(), WHEN, "start recorded");

        a.claimReward(1);
        assertEq(a.lastDays(), 10, "10 days held");
        assertEq(a.lastReward(), 100 ether, "10 * BASE_REWARD");
        assertEq(a.balanceOf(address(this)), 100 ether, "holder credited");
        assertEq(a.totalSupply(), 100 ether, "supply matches");

        assertTrue(a.transfer(HOLDER, 100 ether), "transfer");
        assertEq(a.balanceOf(address(this)), 0, "sender emptied");
        assertEq(a.balanceOf(HOLDER), 100 ether, "recipient credited");
    }
}
