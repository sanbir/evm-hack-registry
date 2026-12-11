// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SetupGame.createSetup
// requires the stop AND the target to sit on the correct side of the start price
// (long: stop below, target above; short: stop above, target below), as Zokyo
// recommended. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/45670-stoploss-and-takeprofit-can-be-set-in-the-same-direction-lea.sol";

// Patch verification for finding 45670 (stop-loss and take-profit on the same side).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45670-stoploss-and-takeprofit-can-be-set-in-the-same-direction-lea_exp.sol.
//
// Run offline: forge test --offline -vv
contract SameDirectionSetupPatchTest is Test {
    /// Same attack, patched SetupGame: the long with stop 15 and target 20 (start 10)
    /// is rejected, so no setup exists, nothing is staked and no pot is paid.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        VoteToken token = exploit.token();
        SetupGame game = exploit.game();

        vm.expectRevert(bytes("Wrong tp or sl price"));
        exploit.run();

        assertFalse(game.created(), "no setup");
        assertFalse(game.slWon(), "stop not paid");
        assertEq(game.paid(), 0, "no pot paid");
        assertEq(token.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(exploit)), 200 ether, "take-profit stake kept");
        assertEq(token.balanceOf(address(game)), 0, "nothing staked");
    }

    /// A correctly ordered long (stop 5 < start 10 < target 20) is still accepted, and
    /// a rise to 25 pays the take-profit side the whole pot.
    function test_patched_validLongStillWorks() public {
        VoteToken token = new VoteToken();
        SetupGame game = new SetupGame(token);
        address tpVoter = address(0xA11CE);
        address slVoter = address(0xB0B);
        token.mint(address(this), 200 ether);
        token.approve(address(game), 200 ether);

        game.createSetup(true, 20, 5);
        assertTrue(game.created(), "long created");

        game.vote(false, tpVoter, 100 ether);
        game.vote(true, slVoter, 100 ether);
        game.resolve(25);

        assertFalse(game.slWon(), "take-profit wins");
        assertEq(game.paid(), 200 ether, "pot");
        assertEq(token.balanceOf(tpVoter), 200 ether, "take-profit voter paid");
        assertEq(token.balanceOf(slVoter), 0, "stop voter not paid");
        assertEq(token.balanceOf(address(game)), 0, "game emptied");
    }

    /// Shorts: a correctly ordered short (target 5 < start 10 < stop 15) is accepted;
    /// a short whose target 12 is above the start (stop 15 also above) is rejected,
    /// although the vulnerable OR accepted it.
    function test_patched_shortChecksBothSides() public {
        SetupGame game = new SetupGame(new VoteToken());

        vm.expectRevert(bytes("Wrong tp or sl price"));
        game.createSetup(false, 12, 15);
        assertFalse(game.created(), "same-direction short rejected");

        game.createSetup(false, 5, 15);
        assertTrue(game.created(), "valid short created");
        assertEq(game.takeProfitPrice(), 5, "target");
        assertEq(game.stopLossPrice(), 15, "stop");
    }

    /// Long with both levels below the start (target 8, stop 5): the OR accepted it,
    /// the AND rejects it.
    function test_patched_longTargetBelowStartRejected() public {
        SetupGame game = new SetupGame(new VoteToken());
        vm.expectRevert(bytes("Wrong tp or sl price"));
        game.createSetup(true, 8, 5);
    }
}
