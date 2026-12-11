// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingManager.queueWithdrawal
// pays the withdrawal from hypeBuffer first and undelegates only the shortfall from the
// current validator, as Kinetiq's post-audit StakingManager does. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58614-h-06-some-stakers-may-fail-to-withdraw-staking-hype-pashov-a.sol";

// Patch verification for finding 58614 (Kinetiq H-06: queueWithdrawal ignores hypeBuffer).
// The control (the withdrawal fails on the original code) is the PoC's own test,
// test/58614-h-06-some-stakers-may-fail-to-withdraw-staking-hype-pashov-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract KinetiqBufferWithdrawPatchTest is Test {
    address internal constant VAL_A = address(0xA);
    address internal constant VAL_B = address(0xB);

    /// Same run, patched manager: the 40 HYPE withdrawal is paid from the buffer and
    /// succeeds, so the run's check that it failed reverts. Replaying the same steps
    /// outside the run shows the staker can now exit with no validator call.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakingManager manager = e.manager();
        L1Write l1 = e.l1();
        User user = e.user();

        vm.expectRevert(bytes("queue should fail without buffer use"));
        e.run{value: 100 ether}();

        // The same steps, one by one: stake 100, switch delegation to the empty VAL_B,
        // queue 40.
        user.doStake{value: 100 ether}();
        user.approveAll();
        assertEq(manager.hypeBuffer(), 50 ether, "50 in buffer");
        assertEq(l1.delegated(VAL_A), 50 ether, "50 on VAL_A");
        manager.setDelegation(VAL_B);

        assertTrue(user.tryQueue(40 ether), "withdrawal queued");
        assertEq(manager.pending(address(user)), 40 ether, "40 pending for the staker");
        assertEq(manager.totalQueuedWithdrawals(), 40 ether, "40 queued in total");
        assertEq(manager.hypeBuffer(), 10 ether, "paid from the buffer");
        assertEq(manager.validatorWithdrawCalls(), 0, "no validator exit");
        assertEq(l1.delegated(VAL_A), 50 ether, "VAL_A stake untouched");
        assertEq(l1.delegated(VAL_B), 0, "VAL_B untouched");
        emit log_named_decimal_uint("buffer after queue", manager.hypeBuffer(), 18);
    }

    /// When the buffer covers only part of a withdrawal, the rest is undelegated from the
    /// current validator; with an empty buffer the whole amount is.
    function test_patched_shortfallUndelegatedFromValidator() public {
        KHYPE k = new KHYPE();
        L1Write l1 = new L1Write();
        StakingManager manager = new StakingManager(k, l1, VAL_A, 50 ether);
        User user = new User(manager, k);
        user.doStake{value: 100 ether}();
        user.approveAll();

        // 70 requested, 50 in buffer: 50 from the buffer, 20 undelegated from VAL_A.
        assertTrue(user.tryQueue(70 ether), "partial-buffer withdrawal");
        assertEq(manager.hypeBuffer(), 0, "buffer spent");
        assertEq(manager.lastValidatorWithdrawAmount(), 20 ether, "only the shortfall");
        assertEq(manager.validatorWithdrawCalls(), 1, "one validator exit");
        assertEq(l1.delegated(VAL_A), 30 ether, "VAL_A 50 - 20");

        // Buffer empty: the next 30 comes entirely from VAL_A.
        assertTrue(user.tryQueue(30 ether), "validator-only withdrawal");
        assertEq(manager.lastValidatorWithdrawAmount(), 30 ether, "full amount");
        assertEq(l1.delegated(VAL_A), 0, "VAL_A emptied");
        assertEq(manager.pending(address(user)), 100 ether, "everything queued");
        assertEq(manager.totalQueuedWithdrawals(), 100 ether, "total queued");

        // A new stake refills the buffer first; a withdrawal it covers needs no validator.
        user.doStake{value: 10 ether}();
        assertEq(manager.hypeBuffer(), 10 ether, "buffer refilled");
        assertEq(l1.delegated(VAL_A), 0, "nothing delegated");
        assertTrue(user.tryQueue(10 ether), "buffer-covered withdrawal");
        assertEq(manager.hypeBuffer(), 0, "buffer spent again");
        assertEq(manager.validatorWithdrawCalls(), 2, "no extra validator exit");
        assertEq(manager.pending(address(user)), 110 ether, "everything queued");
    }

    receive() external payable {}
}
