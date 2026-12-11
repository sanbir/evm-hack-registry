// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CLGauge.getReward passes
// stakerOf[tokenId] into _getReward, which pays that address instead of
// nfp.ownerOf(tokenId), as the Pashov recommendation asks. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58011-c-02-clgauge-sends-kitten-rewards-to-itself-instead-of-to-st.sol";

// Patch verification for finding 58011 (CLGauge sends KITTEN rewards to itself).
// The control (the gauge pays itself on the original code) is the PoC's own test,
// test/58011-c-02-clgauge-sends-kitten-rewards-to-itself-instead-of-to-st_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58011PatchTest is Test {
    uint256 internal constant N = 1000 ether;

    /// Same run, patched gauge: the reward goes to the staker, so the run's check that
    /// the payee was the gauge fails and the run reverts. Replaying the same steps
    /// outside the run shows where the 1000 KITTEN now goes.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Kitten kitten = e.kitten();
        NFP nfp = e.nfp();
        CLGauge gauge = e.gauge();

        vm.expectRevert(bytes("payee was not the gauge"));
        e.run();

        // The run was rolled back: nothing minted, nothing staked.
        assertEq(kitten.balanceOf(address(gauge)), 0, "gauge holds nothing");
        assertEq(nfp.ownerOf(1), address(0), "no NFP minted");

        // The same steps (mint, stake, fund N, notify, claim) with this contract as staker.
        address staker = address(this);
        nfp.mint(staker, 1);
        gauge.stake(1);
        kitten.mint(address(gauge), N);
        gauge.notifyReward(1, N);
        assertEq(nfp.ownerOf(1), address(gauge), "stake still parks the NFP on the gauge");

        gauge.getReward(1);

        assertEq(gauge.lastPaidTo(), staker, "payee is the staker");
        assertEq(kitten.balanceOf(staker), N, "staker is paid N");
        assertEq(kitten.balanceOf(address(gauge)), 0, "gauge keeps nothing");
        assertEq(gauge.rewards(1), 0, "reward consumed once");
        console2.log("staker KITTEN after claim", kitten.balanceOf(staker));
        console2.log("gauge KITTEN after claim", kitten.balanceOf(address(gauge)));
    }

    /// Two stakers, claims made by a third party: each position's reward goes to the
    /// address that staked it, the NFPs stay with the gauge, and a second claim pays nothing.
    function test_patched_eachStakerGetsOwnReward() public {
        Kitten kitten = new Kitten();
        NFP nfp = new NFP();
        CLGauge gauge = new CLGauge(nfp, kitten);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address keeper = makeAddr("keeper");

        nfp.mint(alice, 1);
        nfp.mint(bob, 2);
        vm.prank(alice);
        gauge.stake(1);
        vm.prank(bob);
        gauge.stake(2);

        kitten.mint(address(gauge), 300 ether);
        gauge.notifyReward(1, 100 ether);
        gauge.notifyReward(2, 200 ether);

        vm.prank(keeper);
        gauge.getReward(1);
        vm.prank(bob);
        gauge.getReward(2);

        assertEq(kitten.balanceOf(alice), 100 ether, "alice gets position 1's reward");
        assertEq(kitten.balanceOf(bob), 200 ether, "bob gets position 2's reward");
        assertEq(kitten.balanceOf(keeper), 0, "caller is not the payee");
        assertEq(kitten.balanceOf(address(gauge)), 0, "gauge paid everything out");
        assertEq(nfp.ownerOf(1), address(gauge), "NFP 1 still staked");
        assertEq(nfp.ownerOf(2), address(gauge), "NFP 2 still staked");

        // No double claim: the reward was deleted.
        vm.prank(alice);
        gauge.getReward(1);
        assertEq(kitten.balanceOf(alice), 100 ether, "second claim pays nothing");
    }
}
