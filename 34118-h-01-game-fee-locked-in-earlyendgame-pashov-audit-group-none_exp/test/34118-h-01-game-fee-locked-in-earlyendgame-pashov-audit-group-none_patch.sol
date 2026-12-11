// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Game.earlyEndGame sends the
// deducted gameFee to the treasury and reverts if that transfer fails, as the Pashov Audit
// Group recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/34118-h-01-game-fee-locked-in-earlyendgame-pashov-audit-group-none.sol";

/// A treasury that cannot receive ETH (no receive/fallback).
contract RejectingTreasury {}

// Patch verification for finding 34118 (Curio H-01, game fee locked in earlyEndGame).
// The control (the fee stays in the game on the original code) is the PoC's own test,
// test/34118-h-01-game-fee-locked-in-earlyendgame-pashov-audit-group-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding34118PatchTest is Test {
    /// Same run, patched game: the fee reaches the treasury, so the run's check that
    /// 0.1 ETH is stuck in the game fails. Replaying the same early end as the admin
    /// leaves the game empty and the treasury holding the 0.1 ETH fee.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Game game = e.game();
        Treasury treasury = e.treasury();
        address player = e.player();
        vm.deal(address(this), 2 ether);

        vm.expectRevert(bytes("stuck"));
        e.run{value: 1 ether}();

        // The run was rolled back.
        assertEq(address(game).balance, 0, "rolled back: game");
        assertEq(address(treasury).balance, 0, "rolled back: treasury");
        assertEq(player.balance, 0, "rolled back: player");

        // The same early end the exploit performs (1 ETH pot, called by the game's admin).
        game.fund{value: 1 ether}();
        vm.prank(address(e));
        game.earlyEndGame("match-1", Game.PlayerPayout({payout: 1 ether}));

        assertEq(game.feeTaken(), 0.1 ether, "fee");
        assertEq(player.balance, 0.9 ether, "player paid net");
        assertEq(address(game).balance, 0, "nothing stuck in the game");
        assertEq(address(treasury).balance, 0.1 ether, "treasury received the fee");
        console2.log("game balance after earlyEndGame", address(game).balance);
        console2.log("treasury balance after earlyEndGame", address(treasury).balance);
    }

    /// An honest early end through the patched function: every wei of the pot is paid out,
    /// 90% to the player and 10% to the treasury, and repeated games leave nothing behind.
    function test_patched_earlyEndPaysPlayerAndTreasury() public {
        Treasury treasury = new Treasury();
        Treasury player = new Treasury();
        Game game = new Game(address(treasury), address(player)); // this test is the admin
        vm.deal(address(this), 10 ether);

        game.fund{value: 1 ether}();
        game.earlyEndGame("g1", Game.PlayerPayout({payout: 1 ether}));
        assertEq(address(player).balance, 0.9 ether, "player 0.9");
        assertEq(address(treasury).balance, 0.1 ether, "treasury 0.1");
        assertEq(address(game).balance, 0, "game empty");
        assertEq(game.paidToPlayer(), 0.9 ether, "paidToPlayer");

        game.fund{value: 3 ether}();
        game.earlyEndGame("g2", Game.PlayerPayout({payout: 3 ether}));
        assertEq(address(player).balance, 0.9 ether + 2.7 ether, "player 3.6 total");
        assertEq(address(treasury).balance, 0.1 ether + 0.3 ether, "treasury 0.4 total");
        assertEq(address(game).balance, 0, "fees never accumulate in the game");

        // Only the admin can end a game.
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("admin"));
        game.earlyEndGame("g3", Game.PlayerPayout({payout: 0}));
    }

    /// If the treasury cannot take the fee, the whole early end reverts instead of
    /// silently keeping the fee in the game.
    function test_patched_failedFeeTransferReverts() public {
        RejectingTreasury badTreasury = new RejectingTreasury();
        Treasury player = new Treasury();
        Game game = new Game(address(badTreasury), address(player));
        vm.deal(address(this), 1 ether);
        game.fund{value: 1 ether}();

        vm.expectRevert(bytes("treasury"));
        game.earlyEndGame("g1", Game.PlayerPayout({payout: 1 ether}));
        assertEq(address(game).balance, 1 ether, "pot untouched");
        assertEq(address(player).balance, 0, "player not paid");
    }
}
