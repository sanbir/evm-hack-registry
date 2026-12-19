// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy of the PoC contracts (patch/fix.diff): claimGrandPrize treats a zero
// agents[1].agentId as agent 1 and, because this reduction has no agent NFT, pays
// agents[1].owner when ownerOf of that id is unset. The Exploit and its run are unchanged.
import "../patch/src/test/27587-h-2-winning-agent-id-may-be-uninitialized-when-game-is-over.sol";

// Patch verification for finding 27587 (claimGrandPrize reverts when rank 1 was never swapped).
// The control (the prize stays locked on the original code) is the PoC's own test,
// test/27587-h-2-winning-agent-id-may-be-uninitialized-when-game-is-over_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding27587PatchTest is Test {
    uint256 internal constant N = 1000 ether;

    function _claimRevert() internal pure returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", "claim");
    }

    function _notWinner() internal pure returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", "not winner");
    }

    /// Same run, patched game: the unswapped claim pays, so require(claimReverted) reverts
    /// and nothing from the run is committed. The same seat outside the run pays the 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(_claimRevert());
        e.run();

        assertEq(e.parked(), 0, "run rolled back");
        assertEq(e.winnerId(), 0, "id not committed");
        assertEq(e.winnerGot(), 0, "no recorded payout");
        assertEq(e.stuck(), 0, "no stuck balance committed");
        assertEq(address(e.game()), address(0), "game not committed");
        assertFalse(e.claimReverted(), "failure flag not committed");

        Cash27587 prize = new Cash27587();
        Infiltration27587 game = new Infiltration27587(prize);
        prize.mint(address(game), N);
        game.seatWinner(address(this), false);
        (uint256 id,) = game.agents(1);
        assertEq(id, 0, "stored id stays 0");
        assertEq(game.ownerOf(1), address(0), "ownerOf still unset");

        uint256 paid = game.claimGrandPrize(address(this));
        assertEq(paid, N, "paid");
        assertEq(prize.balanceOf(address(game)), 0, "game emptied");
        assertEq(prize.balanceOf(address(this)), N, "winner holds 1000");
        (uint256 idAfter,) = game.agents(1);
        assertEq(idAfter, 0, "claim does not write the id");
        console2.log("patched paid");
        console2.log(paid);
        console2.log("patched left");
        console2.log(prize.balanceOf(address(game)));
    }

    /// An initialized winner is still paid. A stranger and an empty seat are not,
    /// and a second claim does not pull more than the balance.
    function test_patched_claimPaysSeatedWinner() public {
        Cash27587 seated = new Cash27587();
        Infiltration27587 seatedGame = new Infiltration27587(seated);
        seated.mint(address(seatedGame), N);
        seatedGame.seatWinner(address(this), true);
        (uint256 seatedId,) = seatedGame.agents(1);
        assertEq(seatedId, 1, "initialized id");
        assertEq(seatedGame.ownerOf(1), address(this), "ownerOf set");

        address stranger = address(0xBEEF);
        vm.expectRevert(_notWinner());
        seatedGame.claimGrandPrize(stranger);
        assertEq(seated.balanceOf(address(seatedGame)), N, "stranger left the prize");

        uint256 paid = seatedGame.claimGrandPrize(address(this));
        assertEq(paid, N, "initialized winner paid");
        assertEq(seated.balanceOf(address(seatedGame)), 0, "initialized game empty");
        assertEq(seated.balanceOf(address(this)), N, "initialized winner holds 1000");

        uint256 second = seatedGame.claimGrandPrize(address(this));
        assertEq(second, 0, "second claim pays 0");
        assertEq(seated.balanceOf(address(this)), N, "no second payout");

        Cash27587 fresh = new Cash27587();
        Infiltration27587 freshGame = new Infiltration27587(fresh);
        fresh.mint(address(freshGame), N);
        freshGame.seatWinner(address(this), false);
        vm.expectRevert(_notWinner());
        freshGame.claimGrandPrize(stranger);
        assertEq(fresh.balanceOf(address(freshGame)), N, "unswapped stranger left the prize");
        uint256 unswapped = freshGame.claimGrandPrize(address(this));
        assertEq(unswapped, N, "unswapped winner paid");
        assertEq(fresh.balanceOf(address(freshGame)), 0, "unswapped game empty");

        Cash27587 emptyPrize = new Cash27587();
        Infiltration27587 emptyGame = new Infiltration27587(emptyPrize);
        emptyPrize.mint(address(emptyGame), N);
        vm.expectRevert(_notWinner());
        emptyGame.claimGrandPrize(address(this));
        vm.expectRevert(_notWinner());
        emptyGame.claimGrandPrize(address(0));
        assertEq(emptyPrize.balanceOf(address(emptyGame)), N, "empty seat keeps the prize");
        console2.log("initialized paid");
        console2.log(paid);
        console2.log("unswapped paid");
        console2.log(unswapped);
    }
}
