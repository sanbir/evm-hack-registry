// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the Convex interface
// and withdrawLP call withdraw(uint256,uint256), the rename Entangle shipped for
// Halborn finding 51369. The patched Exploit mints the 100 LP onto RealConvex so
// a successful withdraw can return it. Everything else matches the vulnerable file.
import "../patch/src/test/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu.sol";

// Patch verification for finding 51369 (Curve/Convex withdrawals blocked by witdraw).
// The control (the withdrawal reverts and the LP stays stuck on the original code)
// is the PoC's own test, test/51369-withdrawals-are-blocked-due-to-wrong-function-name-on-the-cu_exp.sol.
//
// Run offline: forge test --offline -vv
contract CurveConvexTypoPatchTest is Test {
    /// Same run, patched chef: withdrawLP succeeds, so the PoC's check that the
    /// selector still fails reverts and the LP is not left frozen by a missing selector.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockLP lp = e.lp();
        CurveCompoundConvexSynthChef chef = e.chef();
        RealConvex convex = e.realConvex();

        assertEq(lp.balanceOf(address(convex)), 100, "setup: Convex holds the LP");
        assertEq(lp.balanceOf(address(chef)), 0, "setup: chef starts empty");
        assertEq(lp.balanceOf(address(e)), 0, "setup: master holds none");

        vm.expectRevert(bytes("wrong selector unexpectedly succeeded"));
        e.run();

        // The run was rolled back: LP is still on Convex, master received none in this tx.
        assertEq(lp.balanceOf(address(convex)), 100, "convex still holds LP after revert");
        assertEq(lp.balanceOf(address(chef)), 0, "chef still empty after revert");
        assertEq(lp.balanceOf(address(e)), 0, "master still holds none after revert");
        assertFalse(e.withdrawalBlocked(), "run reverted before recording the flag");

        // The same chef now completes the withdrawal the original code blocked.
        vm.prank(address(e));
        chef.withdrawLP(7, 100);
        assertEq(lp.balanceOf(address(e)), 100, "master received the LP");
        assertEq(lp.balanceOf(address(chef)), 0, "chef forwarded the LP");
        assertEq(lp.balanceOf(address(convex)), 0, "convex paid out the LP");
    }

    /// An honest master can withdraw LP through the patched chef: Convex pays the
    /// chef, and the chef forwards the same amount to MasterChef.
    function test_patched_withdrawLPReturnsLpToMaster() public {
        MockLP lp = new MockLP();
        RealConvex convex = new RealConvex(lp);
        CurveCompoundConvexSynthChef chef =
            new CurveCompoundConvexSynthChef(address(this), IConvexWithTypo(address(convex)));
        chef.addPool(7, 44, lp);
        lp.mint(address(convex), 100);

        chef.withdrawLP(7, 100);

        assertEq(lp.balanceOf(address(this)), 100, "master received 100 LP");
        assertEq(lp.balanceOf(address(chef)), 0, "chef holds none");
        assertEq(lp.balanceOf(address(convex)), 0, "convex holds none");
    }

    /// onlyMaster still holds: a stranger cannot pull the LP.
    function test_patched_nonMasterCannotWithdraw() public {
        MockLP lp = new MockLP();
        RealConvex convex = new RealConvex(lp);
        CurveCompoundConvexSynthChef chef =
            new CurveCompoundConvexSynthChef(address(this), IConvexWithTypo(address(convex)));
        chef.addPool(7, 44, lp);
        lp.mint(address(convex), 100);

        vm.prank(address(0xB0B));
        vm.expectRevert(bytes("master"));
        chef.withdrawLP(7, 100);

        assertEq(lp.balanceOf(address(convex)), 100, "LP still on convex");
        assertEq(lp.balanceOf(address(this)), 0, "master received none");
    }
}
