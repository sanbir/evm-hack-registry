// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DepositQueue.fillERC20withdrawBuffer
// no longer carries onlyRestakeManager, the fix Renzo shipped for Code4rena H-07
// (Renzo-Protocol/Contracts PR 87, commit 647bc4c). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/33494-h-07-dos-of-completequeuedwithdrawal-when-erc20-buffer-is-fi.sol";

// Patch verification for finding 33494 (completeQueuedWithdrawal reverts while filling the
// ERC20 withdraw buffer). The control (the completion reverts on the original code) is the
// PoC's own test, test/33494-h-07-dos-of-completequeuedwithdrawal-when-erc20-buffer-is-fi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding33494PatchTest is Test {
    uint256 internal constant N = 100e18;

    function _withdrawal(EzETH token, uint256 shares)
        internal
        pure
        returns (Withdrawal memory withdrawal, IERC20[] memory tokens)
    {
        withdrawal.strategies = new address[](1);
        withdrawal.shares = new uint256[](1);
        withdrawal.strategies[0] = address(token);
        withdrawal.shares[0] = shares;
        tokens = new IERC20[](1);
        tokens[0] = token;
    }

    /// Same run, patched DepositQueue: the completion no longer reverts, so the run's check
    /// that it did ("completion did not revert") fails and the run is rolled back. The same
    /// completion, sent by the same admin, now pays the 100 ezETH into the withdraw queue.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EzETH token = e.token();
        WithdrawQueue withdrawQueue = e.withdrawQueue();
        DelegationManager delegationManager = e.delegationManager();
        OperatorDelegator delegator = e.delegator();

        vm.expectRevert(bytes("completion did not revert"));
        e.run();

        // Replay the run's steps as the same admin (the Exploit is the delegator's
        // nativeEthRestakeAdmin) and look at where the 100 ezETH end up.
        token.mint(address(delegationManager), N);
        assertEq(withdrawQueue.getBufferDeficit(address(token)), N, "deficit is the full 100");
        vm.prank(address(e));
        delegator.noteQueuedShares(address(token), N);
        (Withdrawal memory withdrawal, IERC20[] memory tokens) = _withdrawal(token, N);

        vm.prank(address(e));
        delegator.completeQueuedWithdrawal(withdrawal, tokens, 0);

        assertEq(token.balanceOf(address(delegationManager)), 0, "nothing stuck in EigenLayer");
        assertEq(token.balanceOf(address(withdrawQueue)), N, "withdraw queue paid 100 ezETH");
        assertEq(withdrawQueue.bufferFilled(), N, "buffer filled");
        assertEq(withdrawQueue.getBufferDeficit(address(token)), 0, "no deficit left");
        assertEq(delegator.queuedShares(address(token)), 0, "queued shares settled");
        emit log_named_uint("queue paid", token.balanceOf(address(withdrawQueue)));
        emit log_named_uint("stuck ezETH", token.balanceOf(address(delegationManager)));
    }

    /// A withdrawal larger than the deficit fills only the deficit and re-deposits the rest
    /// into EigenLayer; a later completion with a full buffer re-deposits everything.
    function test_patched_completionFillsDeficitAndRedepositsRest() public {
        EzETH token = new EzETH();
        WithdrawQueue withdrawQueue = new WithdrawQueue(address(token), 30e18);
        RestakeManager restakeManager = new RestakeManager();
        DepositQueue depositQueue = new DepositQueue(address(restakeManager), address(withdrawQueue), address(token));
        restakeManager.setDepositQueue(address(depositQueue));
        DelegationManager delegationManager = new DelegationManager(address(token));
        OperatorDelegator delegator =
            new OperatorDelegator(address(this), address(restakeManager), address(delegationManager));

        token.mint(address(delegationManager), N);
        delegator.noteQueuedShares(address(token), N);
        (Withdrawal memory withdrawal, IERC20[] memory tokens) = _withdrawal(token, N);
        delegator.completeQueuedWithdrawal(withdrawal, tokens, 0);

        assertEq(token.balanceOf(address(withdrawQueue)), 30e18, "deficit of 30 filled");
        assertEq(withdrawQueue.bufferFilled(), 30e18, "buffer at target");
        assertEq(token.balanceOf(address(delegationManager)), 70e18, "remaining 70 re-deposited");
        assertEq(token.balanceOf(address(delegator)), 0, "delegator keeps nothing");

        // Buffer is full now: the next completion sends everything back to EigenLayer.
        delegator.noteQueuedShares(address(token), 70e18);
        (withdrawal, tokens) = _withdrawal(token, 70e18);
        delegator.completeQueuedWithdrawal(withdrawal, tokens, 0);
        assertEq(token.balanceOf(address(withdrawQueue)), 30e18, "queue unchanged");
        assertEq(token.balanceOf(address(delegationManager)), 70e18, "all re-deposited");
    }

    /// Without onlyRestakeManager anyone can call the fill, but it only moves the caller's
    /// own approved ezETH into the withdraw queue: a donation, never someone else's funds.
    function test_patched_openFillOnlyMovesCallersTokens() public {
        EzETH token = new EzETH();
        WithdrawQueue withdrawQueue = new WithdrawQueue(address(token), N);
        RestakeManager restakeManager = new RestakeManager();
        DepositQueue depositQueue = new DepositQueue(address(restakeManager), address(withdrawQueue), address(token));
        restakeManager.setDepositQueue(address(depositQueue));

        address donor = makeAddr("donor");
        address victim = makeAddr("victim");
        token.mint(donor, 10e18);
        token.mint(victim, 50e18);

        vm.prank(donor);
        token.safeApprove(address(depositQueue), 10e18);
        vm.prank(donor);
        depositQueue.fillERC20withdrawBuffer(address(token), 10e18);
        assertEq(token.balanceOf(address(withdrawQueue)), 10e18, "donation reached the queue");
        assertEq(withdrawQueue.bufferFilled(), 10e18, "buffer credited");
        assertEq(token.balanceOf(donor), 0, "donor paid its own tokens");

        // A caller cannot pull tokens it was not approved for.
        vm.prank(donor);
        vm.expectRevert(bytes("allowance"));
        depositQueue.fillERC20withdrawBuffer(address(token), 50e18);
        assertEq(token.balanceOf(victim), 50e18, "victim untouched");

        // The asset check is still there.
        vm.expectRevert(bytes("asset"));
        depositQueue.fillERC20withdrawBuffer(address(0xBEEF), 1);
    }
}
