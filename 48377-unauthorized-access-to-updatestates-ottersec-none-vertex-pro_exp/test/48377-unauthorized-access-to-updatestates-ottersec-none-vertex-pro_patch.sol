// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SpotEngine.updateStates()
// requires msg.sender == endpoint (the onlyEndpoint fix Vertex shipped) and rejects
// dt >= 7 days (the bound Vertex's SpotEngine.updateStates also enforces). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, SpotEngine, Usdc, UNIT} from "../patch/src/test/48377-unauthorized-access-to-updatestates-ottersec-none-vertex-pro.sol";

// Patch verification for finding 48377 (updateStates accepts any dt from any caller).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48377-unauthorized-access-to-updatestates-ottersec-none-vertex-pro_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48377PatchTest is Test {
    address constant LENDER = address(0xB0B);
    address constant STRANGER = address(0xBAD);

    /// Same attack, patched engine: the one-year dt is rejected, so the index stays at 1
    /// and the other depositor's 1000 USDC stays in the engine.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SpotEngine engine = e.engine();
        Usdc usdc = e.usdc();
        assertEq(usdc.balanceOf(address(engine)), UNIT * 2, "setup: both deposits");

        vm.expectRevert(bytes("invalid time"));
        e.run();

        assertEq(engine.index(), 1e18, "index unchanged");
        assertEq(usdc.balanceOf(address(engine)), UNIT * 2, "engine keeps 2000");
        assertEq(usdc.balanceOf(address(e)), 0, "caller withdrew nothing");
        assertEq(engine.shares(LENDER), UNIT, "lender shares intact");
        assertEq(engine.shares(address(e)), UNIT, "caller shares intact");
        console2.log("engine cash after blocked attack", usdc.balanceOf(address(engine)));
        console2.log("index after blocked attack", engine.index());
    }

    /// A caller that is not the endpoint cannot call updateStates at all, whatever dt it passes.
    function test_patched_nonEndpointRejected() public {
        SpotEngine engine = new SpotEngine(address(this));
        engine.seed(LENDER, UNIT);

        vm.prank(STRANGER);
        vm.expectRevert(bytes("onlyEndpoint"));
        engine.updateStates(1 days);

        vm.prank(STRANGER);
        vm.expectRevert(bytes("onlyEndpoint"));
        engine.updateStates(365 days);

        assertEq(engine.index(), 1e18, "index unchanged");
    }

    /// The endpoint still accrues interest through updateStates with a real elapsed time,
    /// and depositors withdraw principal plus that interest.
    function test_patched_endpointUpdateAccruesInterest() public {
        SpotEngine engine = new SpotEngine(address(this));
        Usdc usdc = engine.usdc();
        engine.seed(LENDER, UNIT);
        engine.seed(address(this), UNIT);

        // Same-block update: dt 0 leaves the index at 1.
        engine.updateStates(0);
        assertEq(engine.index(), 1e18, "dt 0 keeps index");

        // One honest day at 100% a year: index grows by 1/365.
        engine.updateStates(1 days);
        uint256 expectedIndex = 1e18;
        expectedIndex += expectedIndex * 1 days / 365 days;
        assertEq(engine.index(), expectedIndex, "one day of interest");

        // Just under the 7-day bound is still accepted.
        engine.updateStates(7 days - 1);
        expectedIndex += expectedIndex * (7 days - 1) / 365 days;
        assertEq(engine.index(), expectedIndex, "six-plus days of interest");

        // The endpoint itself is bounded too.
        vm.expectRevert(bytes("invalid time"));
        engine.updateStates(7 days);

        // Honest withdraw pays shares * index, within the engine's cash.
        uint256 got = engine.withdraw();
        assertEq(got, UNIT * expectedIndex / 1e18, "principal plus interest");
        assertGt(got, UNIT, "interest paid");
        assertEq(usdc.balanceOf(address(this)), got, "USDC received");
        assertEq(engine.shares(LENDER), UNIT, "lender shares untouched");
        console2.log("endpoint index after 1d + (7d-1s)", engine.index());
        console2.log("honest withdraw", got);
    }
}
