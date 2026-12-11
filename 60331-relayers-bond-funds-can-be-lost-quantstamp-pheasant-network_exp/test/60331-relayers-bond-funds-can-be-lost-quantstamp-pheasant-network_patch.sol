// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BondManager.executeWithdrawBond
// only checks the amount against bonds and records the request; finalizeWithdrawalBond
// deducts bonds for the amount it pays. This is how Pheasant's shipped BondManager works
// after the Quantstamp fix review. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/60331-relayers-bond-funds-can-be-lost-quantstamp-pheasant-network.sol";

// Patch verification for finding 60331 (a second executeWithdrawBond overwrites the
// pending withdrawal after its amount was already deducted).
// The control (100 stays stuck on the original code) is the PoC's own test,
// test/60331-relayers-bond-funds-can-be-lost-quantstamp-pheasant-network_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding60331PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched manager. The run requires bonds to drop to 900 after the first
    /// request (the buggy early deduction). It now stays 1000, so the run reverts with
    /// "after first" and nothing is marked stuck. Then the run's exact request sequence
    /// (100, then 300 before finalizing) is replayed step by step: nothing is lost.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("after first"));
        e.run();

        assertEq(address(e.mgr()), address(0), "run rolled back");
        assertEq(address(e.marker()), address(0), "no STUCK-BOND marker");

        BondToken token = new BondToken();
        BondManager mgr = new BondManager(token);
        token.mint(address(this), 1000 ether);
        token.approve(address(mgr), 1000 ether);
        mgr.deposit(1, 1000 ether);

        mgr.executeWithdrawBond(1, 100 ether);
        assertEq(mgr.bonds(1), 1000 ether, "request does not deduct");
        mgr.executeWithdrawBond(1, 300 ether); // replaces the 100 request
        assertEq(mgr.bonds(1), 1000 ether, "replacing the request does not deduct");
        mgr.finalizeWithdrawalBond();

        uint256 stuck = token.balanceOf(address(mgr)) - mgr.bonds(1);
        emit log_named_decimal_uint("paid to the depositor", token.balanceOf(address(this)), 18);
        emit log_named_decimal_uint("bonds after finalize", mgr.bonds(1), 18);
        emit log_named_decimal_uint("manager balance", token.balanceOf(address(mgr)), 18);
        emit log_named_decimal_uint("bond tokens stuck", stuck, 18);

        assertEq(token.balanceOf(address(this)), 300 ether, "300 paid");
        assertEq(mgr.bonds(1), 700 ether, "bonds 700, the 100 was never deducted");
        assertEq(token.balanceOf(address(mgr)), 700 ether, "balance matches bonds");
        assertEq(stuck, 0, "nothing stuck");
    }

    /// Honest withdrawals still work: request, finalize, request again; both are paid in
    /// full, bonds always equals the manager's balance, an over-request reverts, and the
    /// rest of the bond can still be withdrawn.
    function test_patched_sequentialWithdrawalsPayInFull() public {
        BondToken token = new BondToken();
        BondManager mgr = new BondManager(token);
        token.mint(address(this), 1000 ether);
        token.approve(address(mgr), 1000 ether);
        mgr.deposit(1, 1000 ether);

        vm.expectRevert(bytes("Insufficient bond balance to withdraw"));
        mgr.executeWithdrawBond(1, 1001 ether);

        mgr.executeWithdrawBond(1, 100 ether);
        mgr.finalizeWithdrawalBond();
        assertEq(mgr.bonds(1), 900 ether, "bonds after 100");
        mgr.executeWithdrawBond(1, 300 ether);
        mgr.finalizeWithdrawalBond();

        emit log_named_decimal_uint("paid to the depositor", token.balanceOf(address(this)), 18);
        emit log_named_decimal_uint("bonds left", mgr.bonds(1), 18);
        assertEq(token.balanceOf(address(this)), 400 ether, "both requests paid");
        assertEq(mgr.bonds(1), 600 ether, "bonds 600");
        assertEq(token.balanceOf(address(mgr)), 600 ether, "balance 600");

        vm.expectRevert(bytes("none"));
        mgr.finalizeWithdrawalBond();

        mgr.executeWithdrawBond(1, 600 ether);
        mgr.finalizeWithdrawalBond();
        assertEq(token.balanceOf(address(this)), 1000 ether, "whole deposit returned");
        assertEq(mgr.bonds(1), 0, "bonds 0");
        assertEq(token.balanceOf(address(mgr)), 0, "manager empty");
    }
}
