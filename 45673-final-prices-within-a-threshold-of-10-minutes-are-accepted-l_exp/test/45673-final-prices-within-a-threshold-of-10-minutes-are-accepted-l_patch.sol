// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UpDown.finalizeGame accepts
// only a report whose timestamp is at most 1 minute after endTime, and no longer accepts
// "any report from the last 10 minutes". This is the check Xyro ships on main
// (commits b19109f and b6cdf10). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/45673-final-prices-within-a-threshold-of-10-minutes-are-accepted-l.sol";

// Patch verification for finding 45673 (Xyro UpDown accepts final prices up to 10 minutes late).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45673-final-prices-within-a-threshold-of-10-minutes-are-accepted-l_exp.sol.
//
// Run offline: forge test --offline -vv
contract FinalPriceWindowPatchTest is Test {
    /// Same attack, patched UpDown: the report from endTime + 9 minutes is rejected, so
    /// neither side is paid on the wrong price and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token = e.token();
        UpDown game = e.game();

        vm.expectRevert(bytes("Old chainlink report"));
        e.run();

        // Nothing was settled on the late price: down got nothing, up got nothing,
        // the stakes never left the players' account.
        assertEq(token.balanceOf(address(e.downV())), 0, "down not paid");
        assertEq(token.balanceOf(address(e.upV())), 0, "up not paid");
        assertEq(token.balanceOf(address(game)), 0, "no stake locked");
        assertEq(token.balanceOf(address(e)), 400 ether, "stakes stay with the players");
        assertEq(e.downPaid(), 0, "downPaid unset");
    }

    function _openGame() internal returns (MockERC20 token, UpDown game, address up, address down) {
        token = new MockERC20();
        game = new UpDown(token, true);
        up = makeAddr("up");
        down = makeAddr("down");
        token.mint(address(this), 200 ether);
        game.open(up, down);
        assertEq(token.balanceOf(address(game)), 200 ether, "stakes locked");
    }

    /// Honest settlement: the report from endTime (price 1100 > 1000) pays the up side.
    function test_patched_endTimeReportPaysTrueWinner() public {
        (MockERC20 token, UpDown game, address up, address down) = _openGame();
        game.finalizeGame(game.endTime());
        assertEq(token.balanceOf(up), 200 ether, "up paid the pot");
        assertEq(token.balanceOf(down), 0, "down paid nothing");
        assertEq(token.balanceOf(address(game)), 0, "pot distributed");
    }

    /// Dropping the "recent report" clause does not block a late finalize: two hours after
    /// the end, the end-time report is still accepted and pays the true winner.
    function test_patched_lateFinalizeWithEndTimeReport() public {
        (MockERC20 token, UpDown game, address up,) = _openGame();
        vm.warp(block.timestamp + 2 hours);
        game.finalizeGame(game.endTime());
        assertEq(token.balanceOf(up), 200 ether, "up paid the pot");
    }

    /// The second vulnerable clause is gone: a report that is fresh relative to now, but
    /// taken two hours after the game ended, is rejected (the original accepted it).
    function test_patched_recentReportLongAfterEndRejected() public {
        (MockERC20 token, UpDown game,, address down) = _openGame();
        vm.warp(block.timestamp + 2 hours);
        uint256 freshTs = block.timestamp - 30;
        vm.expectRevert(bytes("Old chainlink report"));
        game.finalizeGame(freshTs);
        assertEq(token.balanceOf(down), 0, "down not paid");
        assertEq(token.balanceOf(address(game)), 200 ether, "pot still locked");
    }

    /// The window is 1 minute: a report from endTime + 61 s is rejected.
    function test_patched_reportPastOneMinuteRejected() public {
        (, UpDown game,,) = _openGame();
        uint256 ts = game.endTime() + 61;
        vm.warp(ts);
        vm.expectRevert(bytes("Old chainlink report"));
        game.finalizeGame(ts);
    }
}
