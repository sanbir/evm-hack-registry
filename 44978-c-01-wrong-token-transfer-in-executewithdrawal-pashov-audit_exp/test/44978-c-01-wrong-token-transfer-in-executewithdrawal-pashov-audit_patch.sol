// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DepositUSD.executeWithdrawal
// pays the queued amount with usd.transfer instead of an ETH call{value: amount}, as the
// Pashov recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/44978-c-01-wrong-token-transfer-in-executewithdrawal-pashov-audit.sol";

// Patch verification for finding 44978 (Nexus DepositUSD.executeWithdrawal sends ETH).
// The control (the DAI is locked on the original code) is the PoC's own test,
// test/44978-c-01-wrong-token-transfer-in-executewithdrawal-pashov-audit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44978PatchTest is Test {
    event WithdrawalCompleted(address indexed receiver, bytes32 hash);

    bytes32 internal constant HASH = keccak256("nexus-withdrawal");

    /// Same run, patched vault: executeWithdrawal now pays the receiver in DAI, so the
    /// exploit's check that the withdrawal reverted fails and the run is rolled back.
    /// Replaying the same calls step by step shows the receiver is paid and nothing is locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken dai = e.dai();
        DepositUSD vault = e.vault();
        Receiver user = e.user();

        vm.expectRevert(bytes("withdrawal should revert"));
        e.run();

        // Rolled back: no DAI queued, nothing paid, no ETH anywhere.
        assertEq(dai.balanceOf(address(vault)), 0, "nothing locked");
        assertEq(dai.balanceOf(address(user)), 0, "rolled back");
        assertFalse(e.withdrawalReverted(), "flag not stored");

        // The same queue + execute the run performs, with the Exploit as strategy executor.
        dai.mint(address(this), 1000 ether);
        dai.approve(address(vault), 1000 ether);
        vault.queueWithdrawal(address(user), HASH, 1000 ether);
        assertEq(dai.balanceOf(address(vault)), 1000 ether, "queued DAI on the vault");

        vm.prank(address(e));
        vault.executeWithdrawal(address(user), HASH);

        assertEq(dai.balanceOf(address(user)), 1000 ether, "receiver paid 1000 DAI");
        assertEq(dai.balanceOf(address(vault)), 0, "no DAI left locked");
        assertEq(address(vault).balance, 0, "no ETH involved");
        assertEq(address(user).balance, 0, "no ETH sent");
        (, uint256 executedAt) = vault.withdrawals(address(user), HASH);
        assertEq(executedAt, block.timestamp, "withdrawal marked executed");
        console2.log("receiver DAI after patched executeWithdrawal");
        console2.log(dai.balanceOf(address(user)));
    }

    /// The patched withdrawal still works as an executor-only payout: other callers are
    /// rejected, each queued withdrawal pays its own receiver its own amount in the USD
    /// token, records the execution time and emits WithdrawalCompleted.
    function test_patched_executorPaysQueuedWithdrawalsInUsd() public {
        address executor = address(0xE0);
        MockToken dai = new MockToken("DAI");
        DepositUSD vault = new DepositUSD(dai, executor);
        Receiver alice = new Receiver();
        Receiver bob = new Receiver();
        bytes32 h1 = keccak256("w1");
        bytes32 h2 = keccak256("w2");

        dai.mint(address(this), 1000 ether);
        dai.approve(address(vault), type(uint256).max);
        vault.queueWithdrawal(address(alice), h1, 600 ether);
        vault.queueWithdrawal(address(bob), h2, 400 ether);
        assertEq(dai.balanceOf(address(vault)), 1000 ether, "both queued");

        vm.expectRevert(abi.encodeWithSelector(DepositUSD.IncorrectStrategyExecutor.selector, address(this)));
        vault.executeWithdrawal(address(alice), h1);

        vm.warp(1_700_000_000);
        vm.expectEmit(true, false, false, true, address(vault));
        emit WithdrawalCompleted(address(alice), h1);
        vm.prank(executor);
        vault.executeWithdrawal(address(alice), h1);

        assertEq(dai.balanceOf(address(alice)), 600 ether, "alice paid her 600 DAI");
        assertEq(dai.balanceOf(address(bob)), 0, "bob not yet paid");
        assertEq(dai.balanceOf(address(vault)), 400 ether, "bob's 400 still queued");
        (uint256 amount, uint256 executedAt) = vault.withdrawals(address(alice), h1);
        assertEq(amount, 600 ether, "amount record unchanged");
        assertEq(executedAt, 1_700_000_000, "execution time recorded");

        vm.prank(executor);
        vault.executeWithdrawal(address(bob), h2);
        assertEq(dai.balanceOf(address(bob)), 400 ether, "bob paid his 400 DAI");
        assertEq(dai.balanceOf(address(vault)), 0, "vault fully paid out");
    }
}
