// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AssignmentHooks.onProposedBlock
// pulls the ERC20 prover fee from `proposer` instead of `msg.sender` (TaikoL1), as Taiko
// did in PR 15486. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/36001-prover-payment-in-erc20-tokens-always-reverts-sigmaprime-non.sol";

// Patch verification for finding 36001 (ERC20 prover fee is pulled from TaikoL1).
// The control (the payment reverts on the original code) is the PoC's own test,
// test/36001-prover-payment-in-erc20-tokens-always-reverts-sigmaprime-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding36001PatchTest is Test {
    address internal constant PROVER = 0x4444444444444444444444444444444444444444;
    uint256 internal constant FEE = 100 ether;

    /// Same run, patched hook: proposeBlock no longer reverts, so the exploit's check that
    /// the payment reverted fails. Replaying the same steps on the same contracts pays the
    /// prover the full 100 FEE out of the proposer's balance.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeToken token = e.token();
        Proposer proposer = e.proposer();
        AssignmentHooks hooks = e.hooks();
        TaikoL1 taiko = e.taiko();

        vm.expectRevert(bytes("payment should revert"));
        e.run();
        assertEq(token.balanceOf(address(proposer)), 0, "run rolled back: nothing minted");
        assertEq(token.balanceOf(PROVER), 0, "run rolled back: nothing paid");

        // The run's steps without its final checks: mint, approve, TaikoL1 proposes.
        token.mint(address(proposer), FEE);
        proposer.approve(token, address(hooks), FEE);
        taiko.proposeBlock(
            Assignment({feeToken: address(token)}),
            BlockData({assignedProver: PROVER}),
            HookInput({tip: 0}),
            address(proposer),
            FEE
        );

        assertEq(token.balanceOf(PROVER), FEE, "prover paid 100 FEE");
        assertEq(token.balanceOf(address(proposer)), 0, "fee no longer stuck on the proposer");
        assertEq(token.allowance(address(proposer), address(hooks)), 0, "allowance used");
        assertEq(token.balanceOf(address(taiko)), 0, "TaikoL1 was not charged");
        console2.log("prover paid (FEE wei)");
        console2.log(token.balanceOf(PROVER));
    }

    /// The other paths of the patched hook still behave: the ETH branch computes the refund,
    /// the ERC20 branch keeps the tip check and refund, and a proposer who did not approve
    /// enough is not charged (the pull reverts).
    function test_patched_paymentPathsStillWork() public {
        FeeToken token = new FeeToken();
        Proposer proposer = new Proposer();
        AssignmentHooks hooks = new AssignmentHooks();
        TaikoL1 taiko = new TaikoL1(hooks);
        vm.deal(address(this), 10 ether);

        // ETH fee: 1 ETH fee + 0.5 ETH tip out of 2 ETH sent -> 0.5 ETH refund.
        uint256 refund = hooks.onProposedBlock{value: 2 ether}(
            Assignment({feeToken: address(0)}),
            BlockData({assignedProver: PROVER}),
            HookInput({tip: 0.5 ether}),
            address(proposer),
            1 ether
        );
        assertEq(refund, 0.5 ether, "ETH refund");
        vm.expectRevert(bytes("HOOK_ASSIGNMENT_INSUFFICIENT_FEE"));
        hooks.onProposedBlock{value: 1 ether}(
            Assignment({feeToken: address(0)}),
            BlockData({assignedProver: PROVER}),
            HookInput({tip: 0.5 ether}),
            address(proposer),
            1 ether
        );

        // ERC20 fee with an ETH tip, through TaikoL1: the prover gets the tokens,
        // the refund is msg.value - tip.
        token.mint(address(proposer), 150 ether);
        proposer.approve(token, address(hooks), 60 ether);
        refund = hooks.onProposedBlock{value: 1 ether}(
            Assignment({feeToken: address(token)}),
            BlockData({assignedProver: PROVER}),
            HookInput({tip: 0.25 ether}),
            address(proposer),
            60 ether
        );
        assertEq(refund, 0.75 ether, "ERC20 branch refund");
        assertEq(token.balanceOf(PROVER), 60 ether, "prover paid 60");
        assertEq(token.balanceOf(address(proposer)), 90 ether, "proposer charged 60");

        // No allowance left: a second pull of 50 reverts and moves nothing.
        vm.expectRevert(bytes("allowance"));
        taiko.proposeBlock(
            Assignment({feeToken: address(token)}),
            BlockData({assignedProver: PROVER}),
            HookInput({tip: 0}),
            address(proposer),
            50 ether
        );
        assertEq(token.balanceOf(address(proposer)), 90 ether, "proposer unchanged");

        // Tip larger than msg.value still reverts before any token moves.
        proposer.approve(token, address(hooks), 50 ether);
        vm.expectRevert(bytes("HOOK_ASSIGNMENT_INSUFFICIENT_FEE"));
        taiko.proposeBlock{value: 0.1 ether}(
            Assignment({feeToken: address(token)}),
            BlockData({assignedProver: PROVER}),
            HookInput({tip: 0.2 ether}),
            address(proposer),
            50 ether
        );
        assertEq(token.balanceOf(PROVER), 60 ether, "prover unchanged");
    }
}
