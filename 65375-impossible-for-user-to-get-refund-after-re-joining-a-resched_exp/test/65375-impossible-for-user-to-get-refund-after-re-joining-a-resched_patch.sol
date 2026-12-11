// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SessionManager.joinGame()
// rejects a player who was already refunded for that game, the fix Majestic Games
// shipped in engage-protocol commit 3ac5654. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65375-impossible-for-user-to-get-refund-after-re-joining-a-resched.sol";

// Patch verification for finding 65375 (re-join after leaving a rescheduled game locks
// the second entry fee). The control (the fee gets locked on the original code) is the
// PoC's own test, test/65375-impossible-for-user-to-get-refund-after-re-joining-a-resched_exp.sol.
//
// Run offline: forge test --offline -vv
contract RejoinRefundLockPatchTest is Test {
    uint256 constant FEE = 10 ether;
    uint256 constant GAME_ID = 1;

    MockToken tok;
    SessionManager sm;
    Player player;
    uint256 startTime;

    /// Fresh token, SessionManager and Player; this test contract is the game creator.
    function _deployGame() internal {
        tok = new MockToken();
        sm = new SessionManager();
        player = new Player(tok, sm);
        startTime = block.timestamp + 2 days;
        sm.createGame(FEE, address(tok), startTime);
        tok.mint(address(player), FEE * 2);
    }

    /// Same attack, patched SessionManager: the re-join reverts with AlreadyRefunded,
    /// so no second fee is ever taken and nothing can get stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken t = e.tok();
        SessionManager s = e.sm();
        address p = address(e.player());

        vm.expectRevert(abi.encodeWithSelector(SessionManager.AlreadyRefunded.selector, p, GAME_ID));
        e.run();

        // The attack transaction rolled back as a whole: SessionManager holds no fee.
        assertEq(t.balanceOf(address(s)), 0, "no fee held by SessionManager");
        assertEq(t.balanceOf(p), 0, "nothing taken from the player");
        assertFalse(s.hasRefunded(GAME_ID, p), "no refund booked");
    }

    /// The same sequence step by step: the player is refunded on leave, the re-join is
    /// refused before any fee moves, and after the cancel nothing of the player's is locked.
    function test_patched_rejoinRejectedNoFeeLocked() public {
        _deployGame();
        player.doJoin(GAME_ID, FEE);
        sm.rescheduleGame(GAME_ID, startTime + sm.minimumRescheduleTime() + 1);
        player.doLeave(GAME_ID);
        assertEq(tok.balanceOf(address(player)), FEE * 2, "first fee refunded on leave");

        vm.expectRevert(abi.encodeWithSelector(SessionManager.AlreadyRefunded.selector, address(player), GAME_ID));
        player.doJoin(GAME_ID, FEE);

        assertEq(tok.balanceOf(address(sm)), 0, "no second fee taken");
        assertEq(tok.balanceOf(address(player)), FEE * 2, "player keeps both fees");
        assertFalse(sm.contestants(GAME_ID, address(player)), "not a contestant");

        sm.cancelGame(GAME_ID);
        assertEq(tok.balanceOf(address(sm)), 0, "nothing locked after cancel");
        assertEq(tok.balanceOf(address(player)), FEE * 2, "player whole");
    }

    /// Honest flow: a contestant of a cancelled game still gets the entry fee back, once.
    function test_patched_cancelledGameRefundsContestant() public {
        _deployGame();
        player.doJoin(GAME_ID, FEE);
        assertEq(tok.balanceOf(address(sm)), FEE, "fee collected");

        sm.cancelGame(GAME_ID);
        player.doRefund(GAME_ID);
        assertEq(tok.balanceOf(address(sm)), 0, "fee returned");
        assertEq(tok.balanceOf(address(player)), FEE * 2, "player whole");
        assertTrue(sm.hasRefunded(GAME_ID, address(player)), "refund recorded");

        // A second refund is refused (the pool is already empty, then hasRefunded is set).
        vm.expectRevert();
        player.doRefund(GAME_ID);
        assertEq(tok.balanceOf(address(player)), FEE * 2, "no double refund");
    }

    /// Honest flow: joining a fresh game and leaving it after a reschedule still refunds.
    function test_patched_joinAndLeaveRescheduledGame() public {
        _deployGame();
        player.doJoin(GAME_ID, FEE);
        (,,,, uint256 numContestants) = sm.games(GAME_ID);
        assertEq(numContestants, 1, "joined");

        sm.rescheduleGame(GAME_ID, startTime + sm.minimumRescheduleTime() + 1);
        player.doLeave(GAME_ID);
        (,,,, numContestants) = sm.games(GAME_ID);
        assertEq(numContestants, 0, "left");
        assertEq(tok.balanceOf(address(sm)), 0, "fee refunded");
        assertEq(tok.balanceOf(address(player)), FEE * 2, "player whole");
    }
}
