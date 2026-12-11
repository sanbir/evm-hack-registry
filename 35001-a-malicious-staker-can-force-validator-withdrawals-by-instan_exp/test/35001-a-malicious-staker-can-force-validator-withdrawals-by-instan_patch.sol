// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CasimirManager.requestUnstake
// rejects an unstake in the caller's deposit block, and covers a shortfall from ready
// (not yet active) validators before it exits an active one. This is Cyfrin's recommended
// mitigation for finding 35001. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/35001-a-malicious-staker-can-force-validator-withdrawals-by-instan.sol";

// Patch verification for finding 35001 (instant stake + unstake forces a validator exit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35001-a-malicious-staker-can-force-validator-withdrawals-by-instan_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35001PatchTest is Test {
    StakeToken token;
    WithdrawalQueue queue;
    CasimirManager manager;

    /// Same state as the report: one active 32 ETH validator, 31 ETH unassigned.
    function _setUpManager() internal {
        token = new StakeToken();
        queue = new WithdrawalQueue();
        manager = new CasimirManager(token, address(queue));
        token.mint(address(this), 64 ether);
        token.approve(address(manager), type(uint256).max);
        manager.seedActiveValidator(32 ether);
        manager.seedUnassigned(31 ether);
    }

    /// Same attack, patched manager: the same-transaction unstake reverts with
    /// "unstake locked", so no validator is exited and the queue stays empty.
    function test_patched_exploitBlocked() public {
        // 1. The PoC's own Exploit, unchanged: run() reverts at requestUnstake.
        Exploit e = new Exploit();
        vm.expectRevert(bytes("unstake locked"));
        e.run();
        assertEq(e.token().balanceOf(address(e.queue())), 0, "exploit: queue gained nothing");
        assertEq(e.manager().requestedExits(), 0, "exploit: no exit requested");
        assertEq(e.token().balanceOf(address(e)), 64 ether, "exploit: funds rolled back");

        // 2. The same steps one by one, to show the active validator keeps its 32 ETH.
        _setUpManager();
        manager.stake(1 ether);
        assertEq(manager.readyValidatorStake(), 32 ether, "deposit readied a validator");
        vm.expectRevert(bytes("unstake locked"));
        manager.requestUnstake(1 ether);
        assertEq(manager.activeValidatorStake(), 32 ether, "active validator keeps 32 ETH");
        assertEq(token.balanceOf(address(queue)), 0, "withdrawal queue stays empty");
        assertEq(manager.requestedExits(), 0, "no exit requested");
        assertEq(manager.unstakeQueueAmount(), 0, "no unstake queued");
    }

    /// Waiting one block does not bring the forced exit back: the 1 ETH shortfall is taken
    /// from the ready validator the deposit just filled, and the active validator stays.
    function test_patched_nextBlockUnstakeReleasesReadyStake() public {
        _setUpManager();
        manager.stake(1 ether);
        vm.roll(block.number + 1);

        manager.requestUnstake(1 ether);

        assertEq(manager.unstakeQueueAmount(), 1 ether, "unstake queued");
        assertEq(manager.activeValidatorStake(), 32 ether, "active validator not exited");
        assertEq(manager.requestedExits(), 0, "no exit requested");
        assertEq(token.balanceOf(address(queue)), 0, "no 32 ETH beacon withdrawal");
        assertEq(manager.readyValidatorStake(), 0, "ready validator released");
        assertEq(manager.unassignedBalance(), 32 ether, "its 32 ETH is withdrawable again");
        assertEq(manager.getWithdrawableBalance(), 32 ether, "covers the 1 ETH unstake");
    }

    /// A genuine shortfall with no ready stake still exits an active validator, as before.
    function test_patched_genuineShortfallStillExitsValidator() public {
        token = new StakeToken();
        queue = new WithdrawalQueue();
        manager = new CasimirManager(token, address(queue));
        token.mint(address(this), 32 ether);
        token.approve(address(manager), type(uint256).max);
        manager.seedActiveValidator(32 ether);

        manager.requestUnstake(1 ether);

        assertEq(manager.requestedExits(), 1, "one exit requested");
        assertEq(manager.activeValidatorStake(), 0, "active validator exited");
        assertEq(token.balanceOf(address(queue)), 32 ether, "32 ETH sent to the queue");
    }
}
