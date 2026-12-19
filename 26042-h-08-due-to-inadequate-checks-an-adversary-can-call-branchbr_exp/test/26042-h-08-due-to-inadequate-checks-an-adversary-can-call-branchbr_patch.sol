// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched BranchBridgeAgent: retrieveDeposit reverts with NotDepositOwner unless
// msg.sender is getDeposit[_depositNonce].owner, the check Maia shipped on
// eco-c4-contest branch 183-492-688-869. The Exploit and the rest of the file
// are unchanged.
import "../patch/src/test/26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr.sol";

// Patch verification for finding 26042 (permissionless retrieveDeposit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/26042-h-08-due-to-inadequate-checks-an-adversary-can-call-branchbr_exp.sol.
//
// Run from this folder: forge test --offline -vv
contract MaiaRetrieveDepositPoisonPatchTest is Test {
    /// Same attack, patched branch: retrieveDeposit(60) reverts before Root marks
    /// the nonce, so no tokens move.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        DepositToken token = exp.token();
        RootBridgeAgent root = exp.root();
        BranchBridgeAgent branch = exp.branch();
        uint32 nonce = exp.POISON_NONCE();

        assertEq(token.balanceOf(exp.victim()), exp.DEPOSIT_AMT(), "victim funded");
        assertEq(token.balanceOf(address(branch)), 0, "branch starts empty");
        assertFalse(root.executionHistory(root.BRANCH_CHAIN(), nonce), "nonce 60 free");

        vm.expectRevert(BranchBridgeAgent.NotDepositOwner.selector);
        exp.run();

        assertFalse(root.executionHistory(root.BRANCH_CHAIN(), nonce), "nonce 60 not marked");
        assertEq(token.balanceOf(address(branch)), 0, "branch still empty");
        assertEq(token.balanceOf(exp.victim()), exp.DEPOSIT_AMT(), "victim keeps 1000 DEP");
        assertEq(token.balanceOf(address(exp)), 0, "attacker holds no DEP");
        assertFalse(exp.noncePoisoned(), "poison flag unset");
        emit log_named_uint("branch DEP", token.balanceOf(address(branch)));
        emit log_named_uint("victim DEP", token.balanceOf(exp.victim()));
    }

    /// An owner can still retrieve their own deposit, a stranger cannot, and a
    /// deposit that uses nonce 60 bridges because that nonce was never poisoned.
    function test_patched_ownerRetrieveAndDepositBridges() public {
        Exploit exp = new Exploit();
        DepositToken token = exp.token();
        RootBridgeAgent root = exp.root();
        BranchBridgeAgent branch = exp.branch();
        address user = address(0xBEEF);
        uint256 amount = 1000 ether;

        token.mint(user, amount);
        vm.startPrank(user);
        token.approve(address(branch), amount);
        branch.callOutAndBridgeWithNonce(amount, 60);
        vm.stopPrank();

        assertEq(branch.depositNonce(), 60, "assigned nonce 60");
        assertTrue(root.lastSuccess(), "root accepted the deposit");
        assertEq(root.lastResult(), "bridged", "root result");
        assertTrue(root.executionHistory(root.BRANCH_CHAIN(), 60), "nonce 60 executed by the deposit");
        assertEq(token.balanceOf(address(branch)), amount, "branch holds the deposit");
        assertEq(token.balanceOf(user), 0, "user paid 1000 DEP");
        (address owner, uint256 recorded, bool exists) = branch.getDeposit(60);
        assertEq(owner, user, "user owns deposit 60");
        assertEq(recorded, amount, "recorded amount");
        assertTrue(exists, "deposit exists");

        vm.prank(user);
        branch.retrieveDeposit(60);
        assertEq(root.lastResult(), "already executed tx", "owner retrieve reaches root");
        assertEq(token.balanceOf(address(branch)), amount, "retrieve does not move DEP");

        vm.expectRevert(BranchBridgeAgent.NotDepositOwner.selector);
        vm.prank(address(0xBAD));
        branch.retrieveDeposit(60);
        assertEq(token.balanceOf(address(branch)), amount, "stranger retrieve moved nothing");
        emit log_named_uint("bridged DEP", token.balanceOf(address(branch)));
        emit log_named_string("root result", root.lastResult());
    }
}
