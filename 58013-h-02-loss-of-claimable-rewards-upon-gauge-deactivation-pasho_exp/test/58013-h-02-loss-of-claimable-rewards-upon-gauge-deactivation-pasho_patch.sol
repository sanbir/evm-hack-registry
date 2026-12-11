// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Voter.killGauge transfers the
// gauge's accrued claimable to the minter before clearing it, and updateFor sends a dead
// gauge's share to the minter instead of leaving it in the Voter. This is the KittenSwap
// Voter's post-audit behaviour (Velodrome v2's killGauge does the same). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58013-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho.sol";

// Patch verification for finding 58013 (Pashov KittenSwap H-02, killGauge deletes claimable).
// The control (the 1,000 is stranded on the original code) is the PoC's own test,
// test/58013-h-02-loss-of-claimable-rewards-upon-gauge-deactivation-pasho_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58013PatchTest is Test {
    uint256 internal constant REWARD = 1000e18;
    uint256 internal constant WEIGHT = 1000e18;

    /// Same run, patched Voter: killGauge returns the accrued 1,000 to the minter, so the
    /// exploit's final check that the 1,000 is still stuck in the Voter fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        Voter voter = e.voter();
        Gauge gauge = e.gauge();
        assertEq(voter.minter(), address(e), "setup: the distributor is the minter");

        vm.expectRevert(bytes("rewards left the voter"));
        e.run();

        // The run was rolled back as a whole: nothing changed.
        assertEq(token.balanceOf(address(voter)), 0, "voter holds nothing");
        assertEq(token.balanceOf(address(e)), REWARD, "distributor still holds the 1000");

        // Replay the same steps without the final assertion and check where the 1,000 ends up.
        vm.startPrank(address(e));
        token.approve(address(voter), REWARD);
        voter.addGauge(address(gauge), WEIGHT);
        voter.notifyRewardAmount(REWARD);
        voter.updateFor(address(gauge));
        assertEq(voter.claimable(address(gauge)), REWARD, "1000 accrued before the kill");
        assertEq(token.balanceOf(address(voter)), REWARD, "1000 held by the voter before the kill");

        voter.killGauge(address(gauge));
        assertFalse(voter.isAlive(address(gauge)), "gauge is dead");
        assertEq(voter.claimable(address(gauge)), 0, "claimable cleared");
        assertEq(token.balanceOf(address(voter)), 0, "nothing stranded in the voter");
        assertEq(token.balanceOf(address(e)), REWARD, "the 1000 went back to the minter");

        voter.reviveGauge(address(gauge));
        vm.stopPrank();
        assertTrue(voter.isAlive(address(gauge)), "gauge revived");
        assertEq(token.balanceOf(address(voter)), 0, "still nothing stuck after revive");
        console2.log("returned to minter on kill", token.balanceOf(address(e)));
    }

    /// The patched Voter still distributes normally: a live gauge's staker is paid its share,
    /// a dead gauge's later share is returned to the minter on updateFor, and a revived gauge
    /// accrues again. The Voter ends with no unaccounted tokens.
    function test_patched_liveGaugePaysAndDeadGaugeSharesReturn() public {
        RewardToken token = new RewardToken();
        Voter voter = new Voter(address(token)); // this test is council and minter
        address gaugeA = address(0xA11CE);
        address gaugeB = address(0xB0B);
        address stakerA = address(0xAAAA);
        address stakerB = address(0xBBBB);

        token.mint(address(this), 3000e18);
        token.approve(address(voter), type(uint256).max);
        voter.addGauge(gaugeA, 600e18);
        voter.addGauge(gaugeB, 400e18);

        // Epoch 1: both alive, 1000 split 600/400 and paid to the stakers.
        voter.notifyRewardAmount(1000e18);
        voter.updateFor(gaugeA);
        voter.updateFor(gaugeB);
        assertEq(voter.claim(gaugeA, stakerA), 600e18, "A paid 600");
        assertEq(voter.claim(gaugeB, stakerB), 400e18, "B paid 400");

        // Epoch 2: B accrues 400, then is killed: its 400 goes back to the minter.
        voter.notifyRewardAmount(1000e18);
        voter.updateFor(gaugeB);
        uint256 minterBefore = token.balanceOf(address(this));
        voter.killGauge(gaugeB);
        assertEq(token.balanceOf(address(this)) - minterBefore, 400e18, "B's accrued 400 returned on kill");
        voter.updateFor(gaugeA);
        assertEq(voter.claim(gaugeA, stakerA), 600e18, "A still paid its 600");

        // Epoch 3: B is dead when the share is settled, so updateFor returns it to the minter.
        voter.notifyRewardAmount(1000e18);
        minterBefore = token.balanceOf(address(this));
        voter.updateFor(gaugeB);
        assertEq(token.balanceOf(address(this)) - minterBefore, 400e18, "dead B's new 400 returned on update");
        assertEq(voter.claimable(gaugeB), 0, "dead gauge accrues nothing");

        // B is revived and accrues from the next distribution on.
        voter.reviveGauge(gaugeB);
        voter.updateFor(gaugeA);
        assertEq(voter.claim(gaugeA, stakerA), 600e18, "A paid its epoch-3 600");

        token.mint(address(this), 1000e18);
        voter.notifyRewardAmount(1000e18);
        voter.updateFor(gaugeA);
        voter.updateFor(gaugeB);
        assertEq(voter.claim(gaugeB, stakerB), 400e18, "revived B paid 400");
        assertEq(voter.claim(gaugeA, stakerA), 600e18, "A paid 600");

        assertEq(token.balanceOf(stakerA), 2400e18, "A: 4 x 600");
        assertEq(token.balanceOf(stakerB), 800e18, "B: epochs 1 and 4");
        assertEq(token.balanceOf(address(voter)), 0, "no tokens left unaccounted in the voter");
    }
}
