// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GaugeController.vote
// counts an infinite lock's deposit as bias, the formula Yield Basis shipped in
// GaugeController.vote_for_gauge_weights. Everything else is the vulnerable file,
// including Exploit and the attack it runs.
import {
    Exploit,
    Token,
    VotingEscrow,
    GaugeController,
    Alice
} from "../patch/src/test/61924-infinitely-locked-votingescrow-positions-are-not-accounted-d.sol";

// Patch verification for finding 61924 (infinite VotingEscrow locks ignored in
// GaugeController.vote). The control (the attack succeeds on the original code)
// is the PoC's own test, test/61924-infinitely-locked-votingescrow-positions-are-not-accounted-d_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61924PatchTest is Test {
    address constant GAUGE_A = 0xaAaAaAaaAaAaAaaAaAAAAAAAAaaaAaAaAaaAaaAa;
    address constant GAUGE_B = 0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB;

    /// Same attack, patched controller: Alice's infinite vote writes bias 9900,
    /// so the PoC's require(biasA == 0) reverts and the pot is never paid out.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Alice alice = e.alice();

        vm.expectRevert(bytes("infinite vote ignored"));
        e.run();

        assertEq(e.biasA(), 0, "run rolled back");
        assertEq(e.alicePaid(), 0, "no alice payout");
        assertEq(e.bobPaid(), 0, "no bob payout");
        assertEq(token.balanceOf(address(e)), 0, "pot not kept");
        assertEq(token.balanceOf(address(alice)), 0, "alice unpaid");
        console2.log("patched run reverted; pot left unminted");
    }

    /// Honest flow: the same two locks and votes as the attack, then a fair split.
    /// Finite slope-times-dt bias is unchanged.
    function test_patched_infiniteAndFiniteVotesStillSplit() public {
        Token token = new Token();
        VotingEscrow escrow = new VotingEscrow();
        GaugeController gc = new GaugeController(escrow, false);
        Alice alice = new Alice();

        alice.lockInfinite(escrow, 9900 ether);
        escrow.lock(100 ether, 100);
        alice.vote(gc, GAUGE_A, 10_000);
        gc.vote(GAUGE_B, 10_000);

        uint256 biasA = gc.biasOf(GAUGE_A);
        uint256 biasB = gc.biasOf(GAUGE_B);
        assertEq(biasA, 9900 ether, "infinite bias is the lock");
        assertEq(biasB, 100 ether, "finite bias is the lock");

        token.mint(address(this), 10_000 ether);
        uint256 alicePaid = 10_000 ether * biasA / (biasA + biasB);
        uint256 bobPaid = 10_000 ether - alicePaid;
        token.transfer(address(alice), alicePaid);
        assertEq(alicePaid, 9900 ether, "alice 9900");
        assertEq(bobPaid, 100 ether, "bob 100");
        assertEq(token.balanceOf(address(alice)), 9900 ether, "alice paid");
        console2.log("patched alice", alicePaid);
        console2.log("patched bob", bobPaid);
    }

    /// A later infinite vote replaces the stored bias instead of adding on top.
    function test_patched_infiniteRevoteReplacesBias() public {
        VotingEscrow escrow = new VotingEscrow();
        GaugeController gc = new GaugeController(escrow, false);
        Alice alice = new Alice();

        alice.lockInfinite(escrow, 9900 ether);
        alice.vote(gc, GAUGE_A, 10_000);
        assertEq(gc.biasOf(GAUGE_A), 9900 ether, "full weight");

        alice.vote(gc, GAUGE_A, 5_000);
        assertEq(gc.biasOf(GAUGE_A), 4950 ether, "half weight replaces");

        alice.vote(gc, GAUGE_A, 0);
        assertEq(gc.biasOf(GAUGE_A), 0, "zero weight clears");
    }
}
