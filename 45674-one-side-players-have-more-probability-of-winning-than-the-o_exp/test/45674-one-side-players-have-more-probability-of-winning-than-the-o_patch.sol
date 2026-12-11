// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UpDown.finalizeGame pays
// the down side only when the scaled price is strictly lower, and refunds every
// player when it is unchanged, the third case Xyro added in commit f742532
// ("UpDown: equal price case"). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the round it finalizes.
import "../patch/src/test/45674-one-side-players-have-more-probability-of-winning-than-the-o.sol";

// Patch verification for finding 45674 (Xyro UpDown settles a tie as a down win).
// The control (the tie pays the down bettor both stakes on the original code) is the
// PoC's own test, test/45674-one-side-players-have-more-probability-of-winning-than-the-o_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45674PatchTest is Test {
    /// Same round, patched game: the unchanged price refunds both sides, so the
    /// exploit's check that the up bettor was paid nothing fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        address up = address(e.up());
        address treasury = address(e.treasury());
        assertEq(token.balanceOf(treasury), 100 ether, "setup: pot of 100");

        vm.expectRevert(bytes("up paid"));
        e.run();

        // The run was rolled back: the down bettor did not take the up stake.
        assertEq(token.balanceOf(address(e)), 0, "down bettor got nothing extra");
        assertEq(token.balanceOf(up), 0, "rolled back");
        assertEq(token.balanceOf(treasury), 100 ether, "pot intact");

        // Finalizing the same tied round directly refunds each side its 50.
        e.game().finalizeGame();
        assertEq(token.balanceOf(up), 50 ether, "up refunded 50");
        assertEq(token.balanceOf(address(e)), 50 ether, "down refunded 50, not 100");
        assertEq(token.balanceOf(treasury), 0, "treasury empty");
        console2.log("patched tie: up / down receive");
        console2.log(token.balanceOf(up));
        console2.log(token.balanceOf(address(e)));
    }

    /// Price strictly up: the up side still wins the whole pot.
    function test_patched_upWinsOnHigherPrice() public {
        (Token token, PriceOracle oracle, Treasury treasury, UpDown game, UpBettor up) = _round();
        vm.store(address(oracle), bytes32(uint256(0)), bytes32(uint256(1001 ether)));
        game.finalizeGame();
        assertEq(token.balanceOf(address(up)), 100 ether, "up wins both stakes");
        assertEq(token.balanceOf(address(this)), 0, "down loses");
        assertEq(token.balanceOf(address(treasury)), 0, "treasury empty");
    }

    /// Price strictly down: the down side still wins the whole pot.
    function test_patched_downWinsOnLowerPrice() public {
        (Token token, PriceOracle oracle, Treasury treasury, UpDown game, UpBettor up) = _round();
        vm.store(address(oracle), bytes32(uint256(0)), bytes32(uint256(999 ether)));
        game.finalizeGame();
        assertEq(token.balanceOf(address(this)), 100 ether, "down wins both stakes");
        assertEq(token.balanceOf(address(up)), 0, "up loses");
        assertEq(token.balanceOf(address(treasury)), 0, "treasury empty");
    }

    /// A move smaller than the 1e14 scale is still a tie: both sides are refunded.
    function test_patched_subScaleMoveRefunds() public {
        (Token token, PriceOracle oracle, Treasury treasury, UpDown game, UpBettor up) = _round();
        vm.store(address(oracle), bytes32(uint256(0)), bytes32(uint256(1000 ether + 1e13)));
        game.finalizeGame();
        assertEq(token.balanceOf(address(up)), 50 ether, "up refunded");
        assertEq(token.balanceOf(address(this)), 50 ether, "down refunded");
        assertEq(token.balanceOf(address(treasury)), 0, "treasury empty");
    }

    /// One up and one down bettor with 50 each, opened at 1,000e18, fee 0.
    function _round() internal returns (Token token, PriceOracle oracle, Treasury treasury, UpDown game, UpBettor up) {
        token = new Token();
        oracle = new PriceOracle(1000 ether);
        treasury = new Treasury(token);
        game = new UpDown(oracle, treasury, token);
        up = new UpBettor();
        token.mint(address(up), 50 ether);
        token.mint(address(this), 50 ether);
        up.bet(token, game, 50 ether);
        token.approve(address(game), 50 ether);
        game.betDown(50 ether);
        assertEq(game.startingPrice(), uint192(1000 ether / 1e14), "start price");
    }
}
