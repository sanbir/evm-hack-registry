// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StargateSynthChef.depositLP
// approves lpStaking for the LP amount before calling deposit, as Entangle recorded
// solving Halborn #51370. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor.sol";

// Patch verification for finding 51370 (depositLP never approved Stargate staking).
// The control (the deposit is blocked on the original code) is the PoC's own test,
// test/51370-broken-stargate-deposit-flow-due-to-missing-allowance-halbor_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding51370PatchTest is Test {
    /// Same run, patched chef: depositLP succeeds, so the exploit's check that the
    /// deposit was blocked fails and the successful pull is rolled back with run().
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockLP lp = e.lp();
        StargateSynthChef chef = e.chef();
        StargateLPStaking staking = e.staking();

        assertEq(lp.balanceOf(address(chef)), 100, "setup: chef holds 100 LP");
        assertEq(lp.allowance(address(chef), address(staking)), 0, "setup: zero allowance");

        vm.expectRevert(bytes("missing allowance did not block"));
        e.run();

        // run() reverted, so the successful deposit inside it was rolled back.
        assertEq(lp.balanceOf(address(chef)), 100, "chef still holds 100 after revert");
        assertEq(lp.balanceOf(address(staking)), 0, "farm still empty after revert");
        assertFalse(e.depositBlocked(), "blocked flag unset");

        // The same chef, called without the exploit's require, now farms the 100 LP.
        vm.prank(address(e));
        chef.depositLP(1, 100);
        assertEq(lp.balanceOf(address(chef)), 0, "chef LP farmed");
        assertEq(lp.balanceOf(address(staking)), 100, "farm received 100 LP");
    }

    /// An honest master can deposit from the zero-allowance start state, a second
    /// deposit still works after the first allowance is consumed, and a non-master
    /// caller is still rejected.
    function test_patched_depositLPMovesLpToStaking() public {
        MockLP lp = new MockLP();
        StargateLPStaking staking = new StargateLPStaking(lp);
        StargateSynthChef chef = new StargateSynthChef(address(this), staking);
        chef.addPool(1, lp);
        lp.mint(address(chef), 100);

        chef.depositLP(1, 40);
        assertEq(lp.balanceOf(address(chef)), 60, "40 farmed");
        assertEq(lp.balanceOf(address(staking)), 40, "staking holds 40");
        assertEq(lp.allowance(address(chef), address(staking)), 0, "allowance consumed");

        chef.depositLP(1, 60);
        assertEq(lp.balanceOf(address(chef)), 0, "remaining 60 farmed");
        assertEq(lp.balanceOf(address(staking)), 100, "staking holds 100");

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("master"));
        chef.depositLP(1, 1);

        vm.expectRevert();
        chef.depositLP(1, 0);
    }
}
