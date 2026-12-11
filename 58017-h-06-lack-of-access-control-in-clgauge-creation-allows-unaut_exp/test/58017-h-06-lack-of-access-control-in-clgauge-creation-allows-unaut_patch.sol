// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CLGaugeFactory.createGauge
// starts with require(msg.sender == voter, "Only voter can create gauge"), the fix the
// Pashov audit recommended for H-06. Everything else is the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/58017-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut.sol";

// Patch verification for finding 58017 (KittenSwap CLGaugeFactory.createGauge has no access control).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58017-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58017PatchTest is Test {
    uint256 constant FEES = 5_000 ether;

    /// Same attack, patched factory: the attacker's createGauge reverts, so no gauge is
    /// pinned on the pool and its 5000 FEE stay put.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeToken fee = e.fee();
        CLPool pool = e.pool();
        assertEq(fee.balanceOf(address(pool)), FEES, "setup: 5000 FEE accrued on the pool");

        vm.expectRevert(bytes("Only voter can create gauge"));
        e.run();

        assertEq(fee.balanceOf(address(pool)), FEES, "pool keeps its 5000 FEE");
        assertEq(fee.balanceOf(address(this)), 0, "attacker received nothing");
        assertEq(pool.gauge(), address(0), "gauge slot still empty");
        assertEq(e.attackerGauge(), address(0), "no attacker gauge recorded");
    }

    /// Any non-voter caller (here an EOA) is rejected; the slot stays free for the voter.
    function test_patched_nonVoterCannotPinGauge() public {
        Exploit e = new Exploit();
        CLGaugeFactory factory = e.factory();
        CLPool pool = e.pool();

        vm.prank(address(0xA11CE));
        vm.expectRevert(bytes("Only voter can create gauge"));
        factory.createGauge(address(pool), address(0xA11CE), address(0xCAFE), true);

        assertEq(pool.gauge(), address(0), "gauge slot still empty");
    }

    /// The legitimate path still works: Voter.createCLGauge pins the gauge, the factory lists
    /// it, and claimFees pays the 5000 FEE to the protocol bribe chosen by the voter.
    function test_patched_voterCreatesGaugeAndFeesGoToProtocolBribe() public {
        Exploit e = new Exploit();
        FeeToken fee = e.fee();
        CLPool pool = e.pool();
        Voter voter = e.voter();
        CLGaugeFactory factory = e.factory();

        address g = voter.createCLGauge(address(pool));
        assertEq(pool.gauge(), g, "voter gauge pinned on the pool");
        assertTrue(factory.isGauge(g), "factory lists the voter gauge");
        assertEq(factory.gaugeFor(address(pool)), g, "gaugeFor recorded");
        assertEq(CLGauge(g).internalBribe(), voter.protocolBribe(), "bribe set by the voter");

        uint256 paid = CLGauge(g).claimFees();
        assertEq(paid, FEES, "gauge collected 5000 FEE");
        assertEq(fee.balanceOf(voter.protocolBribe()), FEES, "protocol bribe received 5000 FEE");
        assertEq(fee.balanceOf(address(pool)), 0, "pool emptied into the protocol bribe");

        // The one-shot slot is now taken by the real gauge; a second voter create reverts.
        vm.expectRevert(bytes("gauge set"));
        voter.createCLGauge(address(pool));
    }
}
