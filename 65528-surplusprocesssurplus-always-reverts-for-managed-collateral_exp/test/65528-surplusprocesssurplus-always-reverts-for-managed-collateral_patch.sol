// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Parallelizer.processSurplus
// releases the surplus from the manager to the diamond before the self-swap when the
// collateral is managed, as Parallel's fix commit 2dfad62 does with LibManager.release.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/65528-surplusprocesssurplus-always-reverts-for-managed-collateral.sol";

// Patch verification for finding 65528 (processSurplus always reverts for managed collateral).
// The control (processSurplus reverts on the original code) is the PoC's own test,
// test/65528-surplusprocesssurplus-always-reverts-for-managed-collateral_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65528PatchTest is Test {
    uint256 internal constant BASE_6 = 1e6;

    /// Same run, patched Parallelizer: processSurplus no longer reverts, so the run's
    /// check that it did (`require(processReverts, ...)`) fails and the run is rolled back.
    /// Replaying the same steps then shows the 8e6 strategy yield is processed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 eurA = e.eurA();
        MockManager manager = e.manager();
        Parallelizer p = e.parallelizer();

        vm.expectRevert(bytes("processSurplus should revert for managed collat"));
        e.run();
        assertFalse(e.processReverts(), "run rolled back");

        // Same state the run builds: 100e6 minted into the manager, 8e6 yield on the manager.
        eurA.mint(address(this), 100 * BASE_6);
        eurA.approve(address(p), 100 * BASE_6);
        p.mint(100 * BASE_6);
        assertEq(eurA.balanceOf(address(p)), 0, "diamond holds 0 managed collateral");
        eurA.mint(address(manager), 8 * BASE_6);
        assertEq(p.getCollateralSurplus(), 8 * BASE_6, "surplus 8e6");

        // The governor-style call that always reverted now processes the whole surplus.
        uint256 processed = p.processSurplus(0);
        assertEq(processed, 8 * BASE_6, "8e6 surplus processed");
        // The surplus went manager -> diamond -> manager inside the swap: nothing is left
        // on the diamond and the manager still holds all 108e6 of collateral.
        assertEq(eurA.balanceOf(address(p)), 0, "diamond empty after the swap");
        assertEq(manager.totalAssets(), 108 * BASE_6, "collateral back on the manager");
        assertEq(eurA.allowance(address(p), address(p)), 0, "self-approval used up");
        console2.log("patched processSurplus processed", processed);
    }

    /// Managed collateral from a fresh deployment: processSurplus succeeds and the manager
    /// keeps its full balance, as Parallel's own test after the fix asserts.
    function test_patched_managedSurplusIsProcessed() public {
        MockERC20 col = new MockERC20("EURC", "EURC");
        MockManager m = new MockManager(col);
        Parallelizer p = new Parallelizer(col);
        p.setCollateralManager(m, true);

        col.mint(address(this), 50 * BASE_6);
        col.approve(address(p), 50 * BASE_6);
        p.mint(50 * BASE_6);
        assertEq(col.balanceOf(address(m)), 50 * BASE_6, "mint goes to the manager");

        col.mint(address(m), 3 * BASE_6);
        assertEq(p.processSurplus(0), 3 * BASE_6, "3e6 yield processed");
        assertEq(col.balanceOf(address(m)), 53 * BASE_6, "manager balance unchanged");
        assertEq(col.balanceOf(address(p)), 0, "diamond holds no collateral");

        // With no surplus there is still nothing to process.
        MockManager m2 = new MockManager(col);
        Parallelizer p2 = new Parallelizer(col);
        p2.setCollateralManager(m2, true);
        col.mint(address(this), 10 * BASE_6);
        col.approve(address(p2), 10 * BASE_6);
        p2.mint(10 * BASE_6);
        vm.expectRevert(bytes("no surplus"));
        p2.processSurplus(0);
    }

    /// Unmanaged collateral is unchanged: the release is skipped (the manager is unset, so
    /// calling it would revert) and the diamond's own balance covers the surplus.
    function test_patched_unmanagedSurplusUnchanged() public {
        MockERC20 col = new MockERC20("EURC", "EURC");
        Parallelizer p = new Parallelizer(col);
        p.setCollateralManager(MockManager(address(0)), false);

        col.mint(address(this), 100 * BASE_6);
        col.approve(address(p), 100 * BASE_6);
        p.mint(100 * BASE_6);
        col.mint(address(p), 8 * BASE_6);

        assertEq(p.processSurplus(0), 8 * BASE_6, "8e6 processed");
        assertEq(col.balanceOf(address(p)), 108 * BASE_6, "collateral stays on the diamond");
    }
}
