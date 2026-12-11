// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OneVsOneExactPrice.finalize
// pays the opponent only when diff1 > diff2 and refunds both stakes when diff1 == diff2,
// as Xyro shipped in xyro-io/smart-contracts commit 3c194f8. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/45675-the-opponent-has-a-higher-probability-of-winning-than-the-in.sol";

// Patch verification for finding 45675 (an equal-distance tie pays the opponent).
// The control (the tie pays the opponent 20 ETH on the original code) is the PoC's own
// test, test/45675-the-opponent-has-a-higher-probability-of-winning-than-the-in_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45675PatchTest is Test {
    /// Same run, patched game: the 90 / 110 tie around price 100 refunds 10 ETH to each
    /// player, so the exploit's check that it holds both stakes fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Stake stake = e.stake();
        Treasury treasury = e.treasury();
        address initiator = e.initiator();

        vm.expectRevert(bytes("opponent takes both stakes"));
        e.run();

        // Rolled back: each player still holds its own 10 ETH, the treasury holds nothing.
        assertEq(stake.balanceOf(address(e)), 10 ether, "opponent keeps only its own stake");
        assertEq(stake.balanceOf(initiator), 10 ether, "initiator keeps its stake");
        assertEq(stake.balanceOf(address(treasury)), 0, "treasury empty");

        // The same tie, settled on the patched game the exploit deployed, with this test as
        // the opponent: both players get their 10 ETH back.
        OneVsOneExactPrice game = e.game();
        address opponent = address(0x222B);
        stake.mint(opponent, 10 ether);
        stake.approveFor(initiator, address(game), 10 ether);
        stake.approveFor(opponent, address(game), 10 ether);
        game.createGame(initiator, opponent, 90, 110, 10 ether);
        assertEq(stake.balanceOf(address(treasury)), 20 ether, "both stakes escrowed");
        game.finalize(e.FINAL_PRICE());
        assertEq(stake.balanceOf(initiator), 10 ether, "initiator refunded 10");
        assertEq(stake.balanceOf(opponent), 10 ether, "opponent refunded 10, not paid 20");
        assertEq(stake.balanceOf(address(treasury)), 0, "treasury emptied by the refunds");
        console2.log("patched tie: initiator / opponent balance");
        console2.log(stake.balanceOf(initiator));
        console2.log(stake.balanceOf(opponent));
    }

    function _game() internal returns (Stake stake, Treasury treasury, OneVsOneExactPrice game) {
        stake = new Stake();
        treasury = new Treasury(stake);
        game = new OneVsOneExactPrice(stake, treasury);
    }

    function _play(uint256 initiatorPrice, uint256 opponentPrice, uint256 finalPrice)
        internal
        returns (uint256 initiatorBal, uint256 opponentBal, uint256 treasuryBal)
    {
        (Stake stake, Treasury treasury, OneVsOneExactPrice game) = _game();
        address initiator = address(0x111A);
        address opponent = address(0x222B);
        stake.mint(initiator, 10 ether);
        stake.mint(opponent, 10 ether);
        stake.approveFor(initiator, address(game), 10 ether);
        stake.approveFor(opponent, address(game), 10 ether);
        game.createGame(initiator, opponent, initiatorPrice, opponentPrice, 10 ether);
        game.finalize(finalPrice);
        return (stake.balanceOf(initiator), stake.balanceOf(opponent), stake.balanceOf(address(treasury)));
    }

    /// A strictly closer player still wins both stakes on the patched game, either side.
    function test_patched_strictlyCloserPlayerStillWins() public {
        // Price 100: initiator 95 is 5 away, opponent 110 is 10 away -> initiator wins.
        (uint256 i1, uint256 o1, uint256 t1) = _play(95, 110, 100 * 1e14);
        assertEq(i1, 20 ether, "closer initiator takes 20");
        assertEq(o1, 0, "farther opponent gets 0");
        assertEq(t1, 0, "treasury empty");

        // Price 100: initiator 90 is 10 away, opponent 105 is 5 away -> opponent wins.
        (uint256 i2, uint256 o2, uint256 t2) = _play(90, 105, 100 * 1e14);
        assertEq(i2, 0, "farther initiator gets 0");
        assertEq(o2, 20 ether, "closer opponent takes 20");
        assertEq(t2, 0, "treasury empty");
    }

    /// Ties refund both stakes wherever they fall, including a tie at a different mark.
    function test_patched_tieRefundsBothPlayers() public {
        // Price 250: initiator 300 and opponent 200 are both 50 away.
        (uint256 i, uint256 o, uint256 t) = _play(300, 200, 250 * 1e14);
        assertEq(i, 10 ether, "initiator refunded");
        assertEq(o, 10 ether, "opponent refunded");
        assertEq(t, 0, "treasury empty");
    }
}
