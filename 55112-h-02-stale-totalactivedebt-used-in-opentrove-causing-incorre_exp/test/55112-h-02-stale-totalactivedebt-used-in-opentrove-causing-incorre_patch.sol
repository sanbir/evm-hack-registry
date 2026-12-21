// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched TroveManager: openTrove adds composite debt to totalActiveDebt after
// _accrueActiveInterests. The pre-accrual cache is gone. Layout and the
// constructor the exploit calls are unchanged.
import "../patch/src/test/55112-h-02-stale-totalactivedebt-used-in-opentrove-causing-incorre.sol";

// Patch verification for finding 55112 (openTrove writes a stale totalActiveDebt).
// The control (the stale open succeeds on the original code) is the PoC's own test,
// test/55112-h-02-stale-totalactivedebt-used-in-opentrove-causing-incorre_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55112PatchTest is Test {
    /// Same run, patched manager: 1100 + 500 is over the 1599 cap, so the open
    /// reverts and the caller receives no debt tokens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        TroveManager mgr = e.mgr();
        TroveManager fresh = e.fresh();
        MockERC20 debt = e.debt();

        assertEq(mgr.totalActiveDebt(), 1000, "start debt");
        assertEq(mgr.pendingInterest(), 100, "start interest");
        assertEq(debt.balanceOf(address(mgr)), 500, "manager funded");
        assertEq(debt.balanceOf(address(e)), 0, "caller starts at 0");

        vm.expectRevert(bytes("Collateral debt limit reached"));
        e.run();

        assertEq(mgr.totalActiveDebt(), 1000, "debt unchanged");
        assertEq(mgr.pendingInterest(), 100, "interest still pending");
        assertEq(debt.balanceOf(address(e)), 0, "nothing borrowed");
        assertEq(debt.balanceOf(address(mgr)), 500, "manager kept the 500");
        assertEq(fresh.totalActiveDebt(), 1000, "control manager untouched");
        assertEq(fresh.pendingInterest(), 100, "control interest pending");
        assertEq(debt.balanceOf(address(fresh)), 500, "control paid nothing");
        assertEq(e.wrongDebt(), 0, "run rolled back");
        assertEq(e.borrowed(), 0, "no borrow recorded");
        assertFalse(e.fairOpenReverted(), "fresh open was not reached");

        emit log_named_uint("patched totalActiveDebt", mgr.totalActiveDebt());
        emit log_named_uint("patched borrowed", debt.balanceOf(address(e)));
        emit log_named_uint("patched pending interest", mgr.pendingInterest());
    }

    /// An open whose fair total is within the cap still succeeds, and the stored
    /// total includes the 100 of interest. A further unit over the cap reverts
    /// and moves no tokens. The constructor flag does not bring the stale sum back.
    function test_patched_underCapOpenIncludesInterest() public {
        MockERC20 debt = new MockERC20();
        TroveManager mgr = new TroveManager(debt, false);
        debt.mint(address(mgr), 499);

        uint256 written = mgr.openTrove(499);
        assertEq(written, 1599, "1000 + 100 interest + 499");
        assertEq(mgr.totalActiveDebt(), 1599, "stored");
        assertEq(mgr.pendingInterest(), 0, "interest consumed once");
        assertEq(debt.balanceOf(address(this)), 499, "borrower received 499");
        assertEq(debt.balanceOf(address(mgr)), 0, "manager paid 499");

        debt.mint(address(mgr), 1);
        vm.expectRevert(bytes("Collateral debt limit reached"));
        mgr.openTrove(1);
        assertEq(mgr.totalActiveDebt(), 1599, "cap reject leaves the total");
        assertEq(mgr.pendingInterest(), 0, "second accrual adds nothing");
        assertEq(debt.balanceOf(address(mgr)), 1, "rejected open transfers nothing");
        assertEq(debt.balanceOf(address(this)), 499, "borrower stays at 499");

        MockERC20 debt2 = new MockERC20();
        TroveManager flagged = new TroveManager(debt2, true);
        debt2.mint(address(flagged), 400);
        uint256 written2 = flagged.openTrove(400);
        assertEq(written2, 1500, "1000 + 100 + 400");
        assertEq(flagged.totalActiveDebt(), 1500, "flag does not drop interest");
        assertEq(flagged.pendingInterest(), 0, "interest consumed");
        assertEq(debt2.balanceOf(address(this)), 400, "borrower received 400");
        assertEq(debt2.balanceOf(address(flagged)), 0, "manager paid 400");

        emit log_named_uint("under-cap total", written);
        emit log_named_uint("flagged total", written2);
    }
}
