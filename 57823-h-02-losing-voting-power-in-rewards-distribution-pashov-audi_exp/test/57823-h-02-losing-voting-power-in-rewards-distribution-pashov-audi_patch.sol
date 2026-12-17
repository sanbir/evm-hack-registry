// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardsDistributor.ve_for_at
// returns the locked amount for a perpetual lock, and claim pays each id once from the
// pot snapshotted on the first claim. The Exploit and the run it performs are unchanged.
import {
    Exploit,
    NormalLocker,
    RewardToken,
    RewardsDistributor
} from "../patch/src/test/57823-h-02-losing-voting-power-in-rewards-distribution-pashov-audi.sol";

// Patch verification for finding 57823 (Hyperstable H-02, perpetual locks score zero power).
// The control (the perpetual lock is paid 0 on the original code) is the PoC's own test,
// test/57823-h-02-losing-voting-power-in-rewards-distribution-pashov-audi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57823PatchTest is Test {
    uint256 internal constant LOCK = 1_000 ether;
    uint256 internal constant REWARD = 1_000 ether;
    uint256 internal constant T = 7 days;

    /// Same run, patched distributor: the perpetual lock now scores its 1000 of power,
    /// so the run's check that it scored 0 fails and the whole run is rolled back.
    /// The decaying lock no longer takes the pot.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        RewardsDistributor dist = e.dist();
        NormalLocker normal = e.normal();

        vm.expectRevert(bytes("perpetual power is 0"));
        e.run();

        // Rolled back: the decaying lock did not take the 1000 PEG.
        assertEq(token.balanceOf(address(normal)), 0, "decaying lock was not paid the pot");
        assertEq(token.balanceOf(address(dist)), REWARD, "pot still in the distributor");

        // The same state now scores both equal locks equally.
        uint256 perpPower = dist.ve_for_at(dist.perpId(), T);
        uint256 normalPower = dist.ve_for_at(dist.normalId(), T);
        assertEq(perpPower, LOCK, "perpetual lock has its locked amount as power");
        assertEq(normalPower, LOCK, "decaying lock unchanged");
        console2.log("patched perpetual power", perpPower);
        console2.log("patched decaying power", normalPower);

        // The perpetual holder's claim is now its fair half of the pot, not 0.
        uint256 perpPaid = dist.claim(dist.perpId(), T);
        assertEq(perpPaid, REWARD / 2, "perpetual lock paid half");
        assertEq(token.balanceOf(address(e)), REWARD / 2, "perpetual holder received 500 PEG");
        console2.log("patched perpetual claim", perpPaid);
    }

    /// Honest users of the patched distributor: a perpetual lock's power is constant over
    /// time and equal to its locked amount; a non-perpetual lock is still scored by its point.
    /// On one distributor both claims pay 500, the pot ends at 0, and a repeat claim pays 0.
    function test_patched_perpetualLockEarnsItsShare() public {
        RewardToken token = new RewardToken();
        RewardsDistributor dist = new RewardsDistributor(token);
        NormalLocker normal = new NormalLocker();
        address perpOwner = makeAddr("perpetual owner");
        token.mint(address(dist), REWARD);
        uint256 perpId = dist.createPerpetual(perpOwner, LOCK);
        uint256 normalId = dist.createNormal(address(normal), LOCK);

        // Constant power for the perpetual lock, at any time.
        assertEq(dist.ve_for_at(perpId, 0), LOCK, "perpetual power at t=0");
        assertEq(dist.ve_for_at(perpId, T), LOCK, "perpetual power at 7 days");
        assertEq(dist.ve_for_at(perpId, 4 * 365 days), LOCK, "perpetual power at 4 years");
        // The non-perpetual lock still goes through the point formula (bias 1000, slope 0).
        assertEq(dist.ve_for_at(normalId, T), LOCK, "decaying lock power from its point");
        // An id with no lock still has no power.
        assertEq(dist.ve_for_at(99, T), 0, "no lock, no power");

        // Both holders claim on this distributor. Each is paid 500 from the snapshotted pot.
        uint256 perpPaid = dist.claim(perpId, T);
        uint256 normalPaid = dist.claim(normalId, T);
        assertEq(perpPaid, REWARD / 2, "perpetual claim is half the pot");
        assertEq(normalPaid, REWARD / 2, "decaying claim is half the pot");
        assertEq(token.balanceOf(perpOwner), REWARD / 2, "perpetual owner received 500 PEG");
        assertEq(token.balanceOf(address(normal)), REWARD / 2, "decaying holder received 500 PEG");
        assertEq(token.balanceOf(address(dist)), 0, "pot emptied");
        assertEq(dist.claim(perpId, T), 0, "repeat claim pays 0");
        assertEq(token.balanceOf(perpOwner), REWARD / 2, "repeat did not pay again");
    }
}
