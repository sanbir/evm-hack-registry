// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SessionManager.refundCancelledGame
// requires contestants[_gameId][msg.sender], the one-line fix Majority Games shipped in
// Engage-Protocol/engage-protocol commit 7692203. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65373-attacker-can-drain-all-tokens-from-cancelled-game-since-sess.sol";

// Patch verification for finding 65373 (refundCancelledGame does not check the caller joined).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65373-attacker-can-drain-all-tokens-from-cancelled-game-since-sess_exp.sol (test_exploit).
//
// Run offline: forge test --offline -vv
contract RefundCancelledDrainPatchTest is Test {
    uint256 constant FEE = 10 ether;

    /// Same attack, patched SessionManager: the attacker never joined, so its refund call
    /// reverts with NotJoined and the victim's entry fee stays in the pool.
    function test_patched_exploitBlocked() public {
        // 1. The PoC's own Exploit.run(): the drain reverts, rolling back the whole run.
        Exploit e = new Exploit();
        vm.expectRevert(abi.encodeWithSelector(SessionManager.NotJoined.selector, address(e.attacker()), 1));
        e.run();
        assertEq(e.tok().balanceOf(address(e.attacker())), 0, "attacker got nothing");

        // 2. The same steps one by one, so the victim's funds can be checked after the drain attempt.
        MockToken tok = new MockToken();
        SessionManager sm = new SessionManager();
        Victim victim = new Victim(tok, sm);
        Attacker attacker = new Attacker(sm);

        uint256 gameId = sm.createGame(FEE, address(tok));
        tok.mint(address(victim), FEE);
        victim.fundAndJoin(gameId, FEE);
        sm.cancelGame(gameId);

        vm.expectRevert(abi.encodeWithSelector(SessionManager.NotJoined.selector, address(attacker), gameId));
        attacker.drain(gameId);

        assertEq(tok.balanceOf(address(attacker)), 0, "attacker drained nothing");
        assertEq(tok.balanceOf(address(sm)), FEE, "pool keeps the victim's fee");
        (,, uint256 collected,) = sm.gamePools(gameId);
        assertEq(collected, FEE, "totalCollectedAmount unchanged");

        // The legitimate player still gets the refund.
        victim.tryRefund(gameId);
        assertEq(tok.balanceOf(address(victim)), FEE, "victim refunded");
        assertEq(tok.balanceOf(address(sm)), 0, "pool paid out to the contestant");
    }

    /// Refunds still work for every player who joined, exactly once each.
    function test_patched_joinedPlayersRefundedOnce() public {
        MockToken tok = new MockToken();
        SessionManager sm = new SessionManager();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        tok.mint(alice, FEE);
        tok.mint(bob, FEE);

        uint256 gameId = sm.createGame(FEE, address(tok));
        vm.startPrank(alice);
        tok.approve(address(sm), FEE);
        sm.joinGame(gameId);
        vm.stopPrank();
        vm.startPrank(bob);
        tok.approve(address(sm), FEE);
        sm.joinGame(gameId);
        vm.stopPrank();
        assertEq(tok.balanceOf(address(sm)), 2 * FEE, "both fees collected");

        // Refunds are only open once the game is cancelled.
        vm.prank(alice);
        vm.expectRevert(bytes("not cancelled"));
        sm.refundCancelledGame(gameId);

        sm.cancelGame(gameId);

        vm.prank(alice);
        sm.refundCancelledGame(gameId);
        assertEq(tok.balanceOf(alice), FEE, "alice refunded");

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(SessionManager.AlreadyRefunded.selector, alice, gameId));
        sm.refundCancelledGame(gameId);

        vm.prank(bob);
        sm.refundCancelledGame(gameId);
        assertEq(tok.balanceOf(bob), FEE, "bob refunded");
        assertEq(tok.balanceOf(address(sm)), 0, "pool fully returned to contestants");
    }
}
