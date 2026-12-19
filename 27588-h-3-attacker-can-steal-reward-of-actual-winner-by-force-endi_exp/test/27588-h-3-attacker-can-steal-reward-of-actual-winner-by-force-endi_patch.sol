// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): claimGrandPrize pays
// the owner of the sole agent that is still active, not whoever owns agents[1].
// Everything else is the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/27588-h-3-attacker-can-steal-reward-of-actual-winner-by-force-endi.sol";

// Patch verification for finding 27588 (H-3, grand prize paid to slot 1).
// The control (the attacker is paid on the original code) is the PoC's own test,
// test/27588-h-3-attacker-can-steal-reward-of-actual-winner-by-force-endi_exp.sol.
//
// Run offline, from this folder: forge test --offline -vv
contract Finding27588PatchTest is Test {
    /// Same run, patched game: the honest player can claim, so the exploit's
    /// require that they cannot claim reverts and the prize is not minted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockLooksToken prize = e.prize();
        Infiltration game = e.game();
        HonestPlayer honest = e.honestPlayer();

        vm.expectRevert(bytes("harm not demonstrated: honest player could claim"));
        e.run();

        assertEq(prize.balanceOf(address(e)), 0, "attacker was not paid");
        assertEq(prize.balanceOf(address(honest)), 0, "mint rolled back");
        assertFalse(game.prizeClaimed(), "claim rolled back");
        assertEq(game.gameInfo(), 11, "escape rolled back");
        (, address slot1Owner, bool slot1Active) = game.agents(1);
        assertEq(slot1Owner, address(e), "slot 1 still the attacker");
        assertTrue(slot1Active, "slot 1 still active after rollback");
        console2.log("attacker LOOKS");
        console2.log(prize.balanceOf(address(e)));
        console2.log("honest LOOKS");
        console2.log(prize.balanceOf(address(honest)));
        console2.log("active agents");
        console2.log(game.gameInfo());
    }

    /// The last player standing is paid even when they are not parked at slot 1.
    /// The owner of the escaped slot-1 agent is rejected.
    function test_patched_lastActiveAgentReceivesGrandPrize() public {
        MockLooksToken prize = new MockLooksToken();
        Infiltration game = new Infiltration(prize);
        address attacker = makeAddr("attacker");
        address honest = makeAddr("honest");

        vm.startPrank(attacker);
        for (uint256 i; i < 5; i++) {
            game.mint(attacker);
        }
        vm.stopPrank();
        vm.prank(honest);
        uint256 honestId = game.mint(honest);
        vm.startPrank(attacker);
        for (uint256 i; i < 5; i++) {
            game.mint(attacker);
        }
        vm.stopPrank();
        assertEq(honestId, 6, "honest agent");
        assertEq(game.gameInfo(), 11, "all active");

        vm.expectRevert(bytes("game not over"));
        vm.prank(honest);
        game.claimGrandPrize();

        uint256[] memory escapeIds = new uint256[](10);
        for (uint256 i; i < 5; i++) {
            escapeIds[i] = i + 1;
        }
        for (uint256 i; i < 5; i++) {
            escapeIds[5 + i] = 7 + i;
        }
        vm.prank(attacker);
        game.escape(escapeIds);
        assertEq(game.gameInfo(), 1, "only the honest agent remains");

        (, address slot1Owner, bool slot1Active) = game.agents(1);
        assertEq(slot1Owner, attacker, "slot 1 still owned by the attacker");
        assertFalse(slot1Active, "slot 1 has escaped");
        (, address honestOwner, bool honestActive) = game.agents(honestId);
        assertEq(honestOwner, honest, "honest player owns agent 6");
        assertTrue(honestActive, "agent 6 still active");

        vm.expectRevert(Infiltration.GameOver.selector);
        game.startNewRound();

        vm.expectRevert(Infiltration.NotAgentOwner.selector);
        vm.prank(attacker);
        game.claimGrandPrize();
        assertEq(prize.balanceOf(attacker), 0, "attacker unpaid");
        assertFalse(game.prizeClaimed(), "rejected claim did not consume the prize");

        vm.prank(honest);
        game.claimGrandPrize();
        assertEq(prize.balanceOf(honest), game.GRAND_PRIZE(), "honest winner paid");
        assertEq(prize.balanceOf(attacker), 0, "attacker still unpaid");
        assertTrue(game.prizeClaimed(), "prize consumed");

        vm.expectRevert(bytes("already claimed"));
        vm.prank(honest);
        game.claimGrandPrize();

        console2.log("honest LOOKS");
        console2.log(prize.balanceOf(honest));
        console2.log("attacker LOOKS");
        console2.log(prize.balanceOf(attacker));
    }

    /// A sole survivor who really is at slot 1 is still paid. The fix does not
    /// require the winner to have a higher mint id.
    function test_patched_slotOneSurvivorStillPaid() public {
        MockLooksToken prize = new MockLooksToken();
        Infiltration game = new Infiltration(prize);
        address winner = makeAddr("winner");
        address other = makeAddr("other");

        vm.prank(winner);
        game.mint(winner);
        vm.startPrank(other);
        for (uint256 i; i < 4; i++) {
            game.mint(other);
        }
        vm.stopPrank();

        uint256[] memory escapeIds = new uint256[](4);
        escapeIds[0] = 2;
        escapeIds[1] = 3;
        escapeIds[2] = 4;
        escapeIds[3] = 5;
        vm.prank(other);
        game.escape(escapeIds);
        assertEq(game.gameInfo(), 1, "only slot 1 remains");

        vm.expectRevert(Infiltration.NotAgentOwner.selector);
        vm.prank(other);
        game.claimGrandPrize();

        vm.prank(winner);
        game.claimGrandPrize();
        assertEq(prize.balanceOf(winner), game.GRAND_PRIZE(), "slot-1 winner paid");
        assertEq(prize.balanceOf(other), 0, "other unpaid");
        console2.log("slot1 winner LOOKS");
        console2.log(prize.balanceOf(winner));
    }
}
