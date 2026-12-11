// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CLGaugeFactory.createGauge
// now starts with `require(msg.sender == voter, "Only voter can create gauge")`, the
// Pashov Audit Group recommendation for KittenSwap H-06 (and the check upstream
// Velodrome Slipstream's CLGaugeFactory has). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    CLGauge,
    CLGaugeFactory,
    CLPool,
    Voter,
    MarkerToken
} from "../patch/src/test/58157-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut.sol";

// Patch verification for finding 58157 (KittenSwap H-06, permissionless CLGauge creation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58157-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58157PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant NFP = address(0x0FF9);
    address internal constant KITTEN = address(0x417E);
    address internal constant POOL_FACTORY = address(0xF00D);

    /// Same attack, patched factory: the attacker's front-running createGauge reverts,
    /// so the pool's one-shot gauge slot stays free and no DoS is recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CLPool pool = e.pool();
        assertEq(pool.gauge(), address(0), "setup: pool has no gauge");

        vm.expectRevert(bytes("Only voter can create gauge"));
        e.run();

        // The pool's single gauge slot was not consumed and nothing was marked as DoS'd.
        assertEq(pool.gauge(), address(0), "pool gauge slot still free");
        assertEq(pool.nft(), address(0), "pool position manager still unset");
        assertEq(e.attackerGauge(), address(0), "no attacker gauge");
        assertEq(e.marker().balanceOf(SINK), 0, "no DoS harm recorded");

        // The legitimate Voter path, the one the attacker tried to front-run, still succeeds.
        address gauge = e.voter().createCLGauge(POOL_FACTORY, address(pool));
        assertEq(pool.gauge(), gauge, "official gauge bound to the pool");
    }

    /// Direct calls from anyone other than the Voter are rejected, for any pool.
    function test_patched_onlyVoterCanCreateGauge() public {
        Exploit e = new Exploit();
        CLGaugeFactory factory = e.factory();
        CLPool pool = e.pool();

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("Only voter can create gauge"));
        factory.createGauge(address(pool), address(0xBAD), KITTEN, true);
        assertEq(pool.gauge(), address(0), "random caller cannot bind a gauge");
    }

    /// Honest flow: the Voter creates the official gauge, which is initialised with the
    /// Voter's parameters and bound to the pool; the pool's slot remains one-shot.
    function test_patched_voterCreatesGauge() public {
        Exploit e = new Exploit();
        Voter voter = e.voter();
        CLGaugeFactory factory = e.factory();
        CLPool pool = e.pool();

        address gauge = voter.createCLGauge(POOL_FACTORY, address(pool));
        assertTrue(gauge != address(0), "gauge deployed");
        assertEq(pool.gauge(), gauge, "pool bound to the official gauge");
        assertEq(pool.nft(), NFP, "position manager set");

        CLGauge g = CLGauge(gauge);
        assertTrue(g.initialized(), "gauge initialised");
        assertEq(g.pool(), address(pool), "gauge pool");
        assertEq(g.voter(), address(voter), "gauge voter");
        assertEq(g.kitten(), KITTEN, "gauge reward token is the Voter's base");
        assertEq(g.internal_bribe(), address(0xB1B1), "gauge bribe from the Voter");
        assertEq(g.nfp(), NFP, "gauge nfp");
        assertTrue(g.isPool(), "gauge isPool");
        assertEq(factory.voter(), address(voter), "factory voter unchanged");

        // The pool's slot is still one-shot: a second Voter call for the same pool reverts.
        vm.expectRevert();
        voter.createCLGauge(POOL_FACTORY, address(pool));
    }
}
