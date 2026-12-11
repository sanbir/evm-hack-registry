// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CLGauge._getReward pays
// the staker recorded on deposit (staker[nfpTokenId]) instead of nfp.ownerOf(nfpTokenId),
// which after staking is the gauge itself. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58151-c-02-clgauge-sends-kitten-rewards-to-itself-instead-of-to-st.sol";

// Patch verification for finding 58151 (KittenSwap C-02, CLGauge sends KITTEN rewards
// to itself). The control (the reward is stranded on the original code) is the PoC's
// own test, test/58151-c-02-clgauge-sends-kitten-rewards-to-itself-instead-of-to-st_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58151PatchTest is Test {
    uint256 internal constant TOKEN_ID = 42;
    uint256 internal constant REWARD = 1000e18;

    /// Same run, patched gauge: the claim pays the staker, so the exploit's check that
    /// the staker received nothing fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockKitten kitten = e.kitten();
        MockNFP nfp = e.nfp();
        CLGauge gauge = e.gauge();

        vm.expectRevert(bytes("staker unexpectedly received reward"));
        e.run();

        // Rolled back: no loss marked, nothing stranded, the exploit's counters untouched.
        assertEq(kitten.balanceOf(SINK), 0, "no loss marked");
        assertEq(kitten.balanceOf(address(gauge)), 0, "nothing stranded in the gauge");
        assertEq(e.stakerReceived(), 0, "run rolled back");
        assertEq(e.strandedInGauge(), 0, "run rolled back");

        // The same sequence, replayed step by step: the staker is paid the full reward.
        address alice = makeAddr("alice");
        nfp.mint(alice, TOKEN_ID);
        kitten.mint(address(gauge), REWARD);
        vm.prank(alice);
        gauge.stake(TOKEN_ID);
        assertEq(nfp.ownerOf(TOKEN_ID), address(gauge), "gauge holds the NFP");
        gauge.notifyReward(TOKEN_ID, REWARD);

        vm.prank(alice);
        gauge.getReward(TOKEN_ID);
        assertEq(kitten.balanceOf(alice), REWARD, "staker receives the full 1000 KITTEN");
        assertEq(kitten.balanceOf(address(gauge)), 0, "nothing stranded");
        assertEq(gauge.rewards(TOKEN_ID), 0, "reward consumed");
        emit log_named_uint("patched: staker received", kitten.balanceOf(alice));
    }

    /// Two stakers on one gauge: each claim pays its own staker its own reward, a claim
    /// triggered by someone else still pays the staker, and a second claim pays nothing.
    function test_patched_rewardsGoToEachStaker() public {
        MockKitten kitten = new MockKitten();
        MockNFP nfp = new MockNFP();
        CLGauge gauge = new CLGauge(address(kitten), nfp);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address keeper = makeAddr("keeper");

        nfp.mint(alice, 1);
        nfp.mint(bob, 2);
        kitten.mint(address(gauge), 300e18);
        vm.prank(alice);
        gauge.stake(1);
        vm.prank(bob);
        gauge.stake(2);
        gauge.notifyReward(1, 100e18);
        gauge.notifyReward(2, 200e18);

        vm.prank(alice);
        gauge.getReward(1);
        assertEq(kitten.balanceOf(alice), 100e18, "alice paid her reward");

        // Bob's claim triggered by a third party: the KITTEN still goes to Bob.
        vm.prank(keeper);
        gauge.getReward(2);
        assertEq(kitten.balanceOf(bob), 200e18, "bob paid his reward");
        assertEq(kitten.balanceOf(keeper), 0, "caller gets nothing");
        assertEq(kitten.balanceOf(address(gauge)), 0, "gauge paid out everything");

        // Nothing is paid twice.
        vm.prank(alice);
        gauge.getReward(1);
        assertEq(kitten.balanceOf(alice), 100e18, "no double pay");
    }
}
