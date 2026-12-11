// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StrategyWrapper now
// overrides the ERC20 `_update` hook so every transfer moves the sender's
// checkpoint balance to the recipient (Pashov's recommendation for C-02).
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import {
    Exploit,
    StrategyWrapper,
    MiniToken,
    Actor
} from "../patch/src/test/63599-c-02-checkpoints-are-almost-always-outdated-due-to-missing.sol";

// Patch verification for StakeDAO finding 63599 (C-02, missing `_update` override).
// The control (the lock happens on the original code) is the PoC's own test,
// test/63599-c-02-checkpoints-are-almost-always-outdated-due-to-missing_exp.sol.
//
// Run offline: forge test --offline -vv
contract CheckpointUpdatePatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant AMOUNT = 1_000 ether;

    /// Same attack, patched wrapper: Alice's transfer carries her checkpoint to Bob,
    /// so Bob's redeem succeeds. The PoC requires that redeem to revert, so `run()`
    /// reverts with its own message and nothing is marked as locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("expected Bob redeem to revert (checkpoint underflow)"));
        e.run();

        assertFalse(e.bobRedeemReverted(), "no locked redeem recorded");
        assertEq(e.lockedBalance(), 0, "no locked balance recorded");
        assertEq(e.sinkMarkerBalance(), 0, "nothing marked at the sink");

        // The same three steps the Exploit runs (deposit, transfer to Bob, Bob redeems),
        // replayed outside run() so the end state can be inspected.
        MiniToken underlying = new MiniToken("Curve LP", "crvLP");
        StrategyWrapper wrapper = new StrategyWrapper(address(underlying));
        Actor alice = new Actor();
        Actor bob = new Actor();

        underlying.mint(address(alice), AMOUNT);
        alice.approve(address(underlying), address(wrapper), AMOUNT);
        alice.deposit(address(wrapper), AMOUNT);
        alice.transferWrapped(address(wrapper), address(bob), AMOUNT);

        (uint256 bobCp,) = wrapper.userCheckpoints(address(bob));
        assertEq(bobCp, AMOUNT, "checkpoint followed the transfer");

        assertTrue(bob.tryRedeem(address(wrapper), AMOUNT), "Bob's redeem succeeds");
        assertEq(underlying.balanceOf(address(bob)), AMOUNT, "Bob gets the 1000 underlying back");
        assertEq(wrapper.balanceOf(address(bob)), 0, "Bob's wrapper tokens are burned");
        assertEq(underlying.balanceOf(address(wrapper)), 0, "nothing stranded in the wrapper");
    }

    /// Honest flow: deposit, a partial transfer, then both holders redeem exactly what
    /// they hold. Checkpoints track balances at every step, and nobody can redeem
    /// tokens they transferred away.
    function test_patched_partialTransferBothHoldersRedeem() public {
        MiniToken underlying = new MiniToken("Curve LP", "crvLP");
        StrategyWrapper wrapper = new StrategyWrapper(address(underlying));
        Actor alice = new Actor();
        Actor bob = new Actor();

        underlying.mint(address(alice), AMOUNT);
        alice.approve(address(underlying), address(wrapper), AMOUNT);
        alice.deposit(address(wrapper), AMOUNT);
        (uint256 aliceCp,) = wrapper.userCheckpoints(address(alice));
        assertEq(aliceCp, AMOUNT, "deposit checkpoints Alice");

        alice.transferWrapped(address(wrapper), address(bob), 400 ether);
        (aliceCp,) = wrapper.userCheckpoints(address(alice));
        (uint256 bobCp,) = wrapper.userCheckpoints(address(bob));
        assertEq(aliceCp, 600 ether, "Alice checkpoint = her balance");
        assertEq(bobCp, 400 ether, "Bob checkpoint = his balance");
        assertEq(wrapper.balanceOf(address(alice)), aliceCp, "Alice in sync");
        assertEq(wrapper.balanceOf(address(bob)), bobCp, "Bob in sync");

        // Alice cannot redeem the tokens she gave away.
        assertFalse(alice.tryRedeem(address(wrapper), AMOUNT), "Alice cannot redeem 1000");

        assertTrue(alice.tryRedeem(address(wrapper), 600 ether), "Alice redeems her 600");
        assertTrue(bob.tryRedeem(address(wrapper), 400 ether), "Bob redeems his 400");
        assertEq(underlying.balanceOf(address(alice)), 600 ether, "Alice got 600 underlying");
        assertEq(underlying.balanceOf(address(bob)), 400 ether, "Bob got 400 underlying");
        assertEq(wrapper.totalSupply(), 0, "all wrapper tokens burned");
        assertEq(underlying.balanceOf(address(wrapper)), 0, "wrapper fully drained to holders");
    }
}
