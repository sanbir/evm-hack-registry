// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Voter._vote skips a pool whose
// rescaled weight rounds to 0 instead of reverting, as Pashov's H-01 recommendation asks.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/57791-h-01-attacker-can-make-his-vepeg-nft-unpokeable-pashov-audit.sol";

// Patch verification for finding 57791 (a dust vote makes a vePeg NFT unpokeable).
// The control (poke reverts and the stale power is paid on the original code) is the PoC's
// own test, test/57791-h-01-attacker-can-make-his-vepeg-nft-unpokeable-pashov-audit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57791PatchTest is Test {
    uint256 internal constant TOKEN_ID = 7;
    uint256 internal constant STALE = 1_000e18;
    uint256 internal constant CURRENT = 500e18;
    uint256 internal constant REWARD = 3_000e18;

    /// Same run, patched Voter: the poke goes through, so the exploit's own check that the
    /// poke reverted fails and the run is rolled back. Replaying the same state shows the
    /// NFT is repriced to its decayed 500 and paid the fair 1,000, not 1,500.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Voter voter = e.voter();
        RewardToken reward = e.reward();

        vm.expectRevert(bytes("poke should revert"));
        e.run();

        // Rolled back: the holder received nothing.
        assertEq(reward.balanceOf(address(this)), 0, "nothing paid");

        // The same dust-vote state the exploit builds, poked directly.
        voter.seed(TOKEN_ID, 1, STALE - 1, STALE, STALE, CURRENT);
        reward.mint(address(voter), REWARD);
        voter.poke(TOKEN_ID); // no longer reverts
        assertEq(voter.usedWeights(TOKEN_ID), CURRENT, "power updated to the decayed 500");
        assertEq(voter.votes(TOKEN_ID, e.dustPool()), 0, "dust pool skipped");
        assertEq(voter.votes(TOKEN_ID, e.preferredPool()), (STALE - 1) * CURRENT / STALE, "preferred rescaled");

        voter.distribute(TOKEN_ID, REWARD, address(this));
        assertEq(voter.attackerPaid(), 1_000e18, "paid 1000");
        assertEq(voter.fairPay(), 1_000e18, "fair 1000");
        assertEq(reward.balanceOf(address(this)), 1_000e18, "received the fair 1000, not 1500");
        console2.log("patched usedWeights", voter.usedWeights(TOKEN_ID));
        console2.log("patched pay", voter.attackerPaid());
    }

    /// An honest NFT with two non-dust votes is poked exactly as before: each weight is
    /// rescaled to the decayed balance and the power follows it.
    function test_patched_pokeRescalesHonestVotes() public {
        Exploit e = new Exploit();
        Voter voter = e.voter();
        VePeg ve = e.ve();

        voter.seed(3, 400e18, 600e18, STALE, STALE, CURRENT);
        voter.poke(3);
        assertEq(voter.usedWeights(3), CURRENT, "power 500");
        assertEq(voter.votes(3, e.dustPool()), 200e18, "400 -> 200");
        assertEq(voter.votes(3, e.preferredPool()), 300e18, "600 -> 300");

        // A second poke after a further decay rescales again from the stored votes.
        ve.setBalance(3, 250e18);
        voter.poke(3);
        assertEq(voter.usedWeights(3), 250e18, "power 250");
        assertEq(voter.votes(3, e.dustPool()), 100e18, "200 -> 100");
        assertEq(voter.votes(3, e.preferredPool()), 150e18, "300 -> 150");
    }
}
