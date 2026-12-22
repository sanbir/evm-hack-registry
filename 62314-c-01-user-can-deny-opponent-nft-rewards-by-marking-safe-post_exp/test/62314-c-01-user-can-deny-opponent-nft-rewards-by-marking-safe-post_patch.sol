// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Game.markBeetleSafe refuses a token
// that is already recorded in a battle, as Shieldify recommended (finding 62314, C-01).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {
    BeetleNFT,
    Exploit,
    Game,
    Opponent
} from "../patch/src/test/62314-c-01-user-can-deny-opponent-nft-rewards-by-marking-safe-post.sol";

// Patch verification for finding 62314 (markBeetleSafe after a lost battle blocks the winner's claim).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62314-c-01-user-can-deny-opponent-nft-rewards-by-marking-safe-post_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62314PatchTest is Test {
    /// Same attack, patched Game: the post-battle markBeetleSafe reverts, so run() is rolled back
    /// and no shield is ever stored.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BeetleNFT nft = e.nft();
        Game game = e.game();
        Opponent opponent = e.opponent();

        vm.expectRevert(bytes("battle already recorded"));
        e.run();

        assertEq(game.safeBeetle(address(e)), 0, "no shield stored");
        assertFalse(game.claimBlocked(), "no claim was blocked");
        assertEq(nft.balanceOf(address(game)), 0, "no beetle locked in the game");
        assertEq(nft.balanceOf(address(opponent)), 0, "run rolled back");
        assertEq(e.opponentBalance(), 0, "exploit state rolled back");
        assertEq(e.locked(), 0, "exploit state rolled back");
    }

    /// The attack's steps one by one against the patched Game: the loser cannot shield the lost
    /// beetle, and the winner's claim transfers it.
    function test_patched_winnerClaimsLostBeetle() public {
        BeetleNFT nft = new BeetleNFT();
        Game game = new Game(nft);
        Opponent opponent = new Opponent();
        nft.mint(address(this), 1);
        nft.approve(address(game), 1);
        game.stake(1);
        game.finishBattle(address(opponent), address(this), 1);

        vm.expectRevert(bytes("battle already recorded"));
        game.markBeetleSafe(1);
        assertEq(game.safeBeetle(address(this)), 0, "shield not stored");

        opponent.claim(game, 1);
        assertFalse(game.claimBlocked(), "claim not blocked");
        assertEq(nft.balanceOf(address(opponent)), 1, "winner receives the beetle");
        assertEq(nft.ownerOf(1), address(opponent), "winner owns the beetle");
        assertEq(nft.balanceOf(address(game)), 0, "game no longer holds it");
        assertEq(game.isStaked(1), address(0), "stake cleared");
    }

    /// Honest use still works: a staker marks a beetle safe before any battle, can move the shield
    /// to another staked beetle, and a safe beetle that later loses still keeps its protection.
    function test_patched_markSafeBeforeBattleStillWorks() public {
        BeetleNFT nft = new BeetleNFT();
        Game game = new Game(nft);
        Opponent opponent = new Opponent();
        nft.mint(address(this), 1);
        nft.mint(address(this), 2);
        nft.approve(address(game), 1);
        game.stake(1);
        nft.approve(address(game), 2);
        game.stake(2);

        game.markBeetleSafe(2);
        assertEq(game.safeBeetle(address(this)), 2, "beetle 2 marked safe");
        game.markBeetleSafe(1);
        assertEq(game.safeBeetle(address(this)), 1, "shield moved to beetle 1");

        // Only the owner of the stake can mark it.
        vm.prank(makeAddr("stranger"));
        vm.expectRevert(Game.InvalidTokenOwner.selector);
        game.markBeetleSafe(1);

        // A beetle marked safe before the battle is still protected, as designed.
        game.finishBattle(address(opponent), address(this), 1);
        opponent.claim(game, 1);
        assertTrue(game.claimBlocked(), "pre-battle shield honored");
        assertEq(nft.balanceOf(address(opponent)), 0, "safe beetle not taken");
        assertEq(game.isStaked(1), address(this), "still staked to the owner");
    }
}
