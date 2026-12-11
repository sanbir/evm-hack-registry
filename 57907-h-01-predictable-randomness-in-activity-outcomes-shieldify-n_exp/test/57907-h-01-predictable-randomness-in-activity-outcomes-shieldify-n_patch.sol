// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Game.doActivity no longer rolls
// keccak256(penguinId, block.timestamp, salt). It records a randomness request, and the roll is
// made in rawFulfillRandomWords from a word only the VRF coordinator can deliver, in a later
// transaction (Shieldify's recommendation: Chainlink VRF). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {Exploit, Game, MockToken} from "../patch/src/test/57907-h-01-predictable-randomness-in-activity-outcomes-shieldify-n.sol";

// Patch verification for finding 57907 (Shieldify H-01, PenguinGotchi predictable activity roll).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57907-h-01-predictable-randomness-in-activity-outcomes-shieldify-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract PredictableRollPatchTest is Test {
    uint256 constant PENGUIN = 1;
    uint256 constant REWARD = 1000 ether;
    address constant COORDINATOR = 0x271682DEB8C4E0901D1a1550aD2e64D568E69909;
    bytes constant SIG = hex"01020304";

    /// Same attack, patched Game: the salt the attacker previewed as a win is submitted, but
    /// doActivity pays nothing in that call, so run()'s own check reverts the whole run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Game game = e.game();
        MockToken token = e.token();

        vm.expectRevert(bytes("reward was not paid"));
        e.run();

        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(game.paidOut(), 0, "nothing paid out");
        assertEq(game.lastRequestId(), 0, "run rolled back");

        // The same steps with the pot funded outside the reverting run: the previewed winning
        // salt buys only a pending request, and the pot stays in the game.
        token.mint(address(game), REWARD);
        game.authorize(address(this));
        bytes32 salt;
        uint256 preview = 100;
        for (uint256 i = 0; i < 64 && preview >= 50; ++i) {
            salt = bytes32(i);
            preview = uint256(keccak256(abi.encodePacked(PENGUIN, block.timestamp, salt))) % 100;
        }
        assertLt(preview, 50, "the attacker still finds a salt that the old code would pay");

        uint256 paid = game.doActivity(PENGUIN, salt, SIG);
        assertEq(paid, 0, "no reward in the requesting call");
        assertEq(token.balanceOf(address(this)), 0, "attacker balance 0");
        assertEq(token.balanceOf(address(game)), REWARD, "pot stays in the game");
        assertEq(game.requestPlayer(1), address(this), "only a pending request");

        // The caller cannot supply the random word themselves.
        uint256[] memory words = new uint256[](1);
        words[0] = 0;
        vm.expectRevert(bytes("only coordinator"));
        game.rawFulfillRandomWords(1, words);
        assertEq(token.balanceOf(address(game)), REWARD, "pot still in the game");
    }

    /// Honest play still works: a request is settled by the coordinator's word, a winning roll
    /// pays the requester 1000 and a losing roll pays nothing; a request settles only once.
    function test_patched_vrfWordSettlesTheActivity() public {
        MockToken token = new MockToken();
        Game game = new Game(address(token));
        token.mint(address(game), REWARD);
        address player = makeAddr("player");
        game.authorize(player);

        // Pick a word whose roll wins and one whose roll loses for penguin 1.
        uint256 winWord;
        uint256 loseWord;
        bool haveWin;
        bool haveLose;
        for (uint256 w = 0; !(haveWin && haveLose); ++w) {
            uint256 r = uint256(keccak256(abi.encodePacked(PENGUIN, w))) % 100;
            if (r < 50 && !haveWin) (winWord, haveWin) = (w, true);
            if (r >= 50 && !haveLose) (loseWord, haveLose) = (w, true);
        }

        // Losing roll: request, settle, nothing paid.
        vm.prank(player);
        assertEq(game.doActivity(PENGUIN, bytes32(0), SIG), 0, "request pays 0");
        uint256[] memory words = new uint256[](1);
        words[0] = loseWord;
        vm.prank(COORDINATOR);
        game.rawFulfillRandomWords(1, words);
        assertGe(game.lastRoll(), 50, "losing roll");
        assertEq(token.balanceOf(player), 0, "loss pays 0");
        assertEq(token.balanceOf(address(game)), REWARD, "pot kept");

        // Winning roll: request, settle, 1000 paid to the requester.
        vm.prank(player);
        game.doActivity(PENGUIN, bytes32(uint256(1)), SIG);
        words[0] = winWord;
        vm.prank(COORDINATOR);
        game.rawFulfillRandomWords(2, words);
        assertLt(game.lastRoll(), 50, "winning roll");
        assertEq(token.balanceOf(player), REWARD, "win pays the requester 1000");
        assertEq(game.paidOut(), REWARD, "paidOut recorded");

        // A settled request cannot be settled again.
        vm.prank(COORDINATOR);
        vm.expectRevert(bytes("unknown request"));
        game.rawFulfillRandomWords(2, words);

        // The signature gate is unchanged.
        vm.prank(makeAddr("stranger"));
        vm.expectRevert(bytes("signer"));
        game.doActivity(PENGUIN, bytes32(0), SIG);
    }
}
