// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): WheelOfGuantune._handleRewardPayout
// credits extra spins, the SPIN token and gPoints to `user` (the player stored on the spin
// request) instead of msg.sender (always the VRF coordinator), as Shieldify's C-02
// recommendation asks. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/45547-c-02-incorrect-receiver-of-extraspins-and-gpoints-in-handle.sol";

// Patch verification for finding 45547 (Guanciale Stake C-02).
// The control (the coordinator receives the player's reward on the original code) is the
// PoC's own test, test/45547-c-02-incorrect-receiver-of-extraspins-and-gpoints-in-handle_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45547PatchTest is Test {
    /// Same run, patched wheel: the reward reaches the player, so the exploit's check that the
    /// player got nothing fails and the run is rolled back. The coordinator never receives
    /// the spin, the gPoints or the SPIN token.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        WheelOfGuantune wheel = e.wheel();
        SpinToken spin = e.spin();
        address coord = address(e.coordinator());
        address player = address(e.player());

        vm.expectRevert(bytes("player got spins"));
        e.run();

        // Rolled back: the coordinator holds nothing.
        assertEq(wheel.extraSpinsOfUser(coord), 0, "coordinator spins");
        assertEq(wheel.gPointsOfUser(coord), 0, "coordinator points");
        assertEq(spin.balanceOf(coord), 0, "coordinator SPIN");

        // The same two steps, outside the exploit's assertions: the reward goes to the player.
        uint256 id = Player(player).spin(wheel);
        Coordinator(coord).fulfill(wheel, id);
        assertEq(wheel.extraSpinsOfUser(player), 1, "player spins");
        assertEq(wheel.gPointsOfUser(player), 5, "player points");
        assertEq(spin.balanceOf(player), 1 ether, "player SPIN");
        assertEq(wheel.extraSpinsOfUser(coord), 0, "coordinator still 0 spins");
        assertEq(wheel.gPointsOfUser(coord), 0, "coordinator still 0 points");
        assertEq(spin.balanceOf(coord), 0, "coordinator still 0 SPIN");
        console2.log("player extra spins", wheel.extraSpinsOfUser(player));
        console2.log("player gPoints", wheel.gPointsOfUser(player));
    }

    /// Several players spin and are fulfilled in a different order: each one is credited
    /// exactly its own reward, totals add up, and only the coordinator can fulfill.
    function test_patched_eachPlayerGetsOwnReward() public {
        SpinToken spin = new SpinToken();
        Coordinator c = new Coordinator();
        WheelOfGuantune wheel = new WheelOfGuantune(address(c), spin);
        Player alice = new Player();
        Player bob = new Player();

        uint256 idA = alice.spin(wheel);
        uint256 idB = bob.spin(wheel);
        uint256 idA2 = alice.spin(wheel);

        vm.expectRevert(bytes("only vrf"));
        wheel.rawFulfillRandomWords(idA);

        c.fulfill(wheel, idB);
        assertEq(wheel.extraSpinsOfUser(address(bob)), 1, "bob spins");
        assertEq(wheel.extraSpinsOfUser(address(alice)), 0, "alice not yet");
        c.fulfill(wheel, idA);
        c.fulfill(wheel, idA2);

        assertTrue(wheel.getSpinRequest(idA).isFulfilled, "A fulfilled");
        assertEq(wheel.extraSpinsOfUser(address(alice)), 2, "alice spins");
        assertEq(wheel.gPointsOfUser(address(alice)), 10, "alice points");
        assertEq(wheel.gPointsOfUser(address(bob)), 5, "bob points");
        assertEq(spin.balanceOf(address(alice)), 2 ether, "alice SPIN");
        assertEq(spin.balanceOf(address(bob)), 1 ether, "bob SPIN");
        assertEq(spin.totalSupply(), 3 ether, "SPIN supply");
        assertEq(wheel.totalGPoints(), 15, "total gPoints");
        assertEq(wheel.extraSpinsOfUser(address(c)), 0, "coordinator spins");
        assertEq(spin.balanceOf(address(c)), 0, "coordinator SPIN");
    }
}
