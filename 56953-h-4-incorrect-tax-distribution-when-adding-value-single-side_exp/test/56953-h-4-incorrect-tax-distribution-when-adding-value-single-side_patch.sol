// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): addValueSingle
// distributes the single-sided tax against the previous valueStaked, then
// harvests and credits the new stake, matching Burve commit 3e12059.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/56953-h-4-incorrect-tax-distribution-when-adding-value-single-side.sol";

// Patch verification for finding 56953 (single-sided tax distributed after
// valueStaked was incremented). The control (Alice is diluted on the original
// code) is the PoC's own test,
// test/56953-h-4-incorrect-tax-distribution-when-adding-value-single-side_exp.sol.
//
// Run offline: forge test --offline -vv
contract TaxDilutionPatchTest is Test {
    uint256 internal constant SEED = 100 ether;
    uint256 internal constant ALICE_VAL = 100 ether;
    uint256 internal constant BOB_VAL = 500 ether;
    uint256 internal constant TAX_BPS = 100;
    uint256 internal constant TAX = 5 ether;
    // (5e18 << 128) / 200e18, then Alice's 200e18 share, truncated: 5e18 - 1 wei.
    uint256 internal constant FAIR_ALICE = 4999999999999999999;

    /// Same attack, patched Closure: tax is indexed against the 200e18 already
    /// staked, Bob checkpoints after that update, and the PoC's
    /// require(bobGot > 0) reverts. Alice is not diluted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Closure closure = e.closure();
        MockERC20 token = e.token();
        LP alice = e.alice();
        LP bob = e.bob();

        vm.expectRevert(bytes("bob wrongly accrued own tax share"));
        e.run();

        // run() rolled back: no stake, no tax, Alice collected nothing.
        assertEq(closure.valueStaked(), 0, "stake moved");
        assertEq(closure.taxHeld(), 0, "tax held");
        assertEq(token.balanceOf(address(alice)), 0, "alice paid");
        assertEq(token.balanceOf(address(bob)), 0, "bob paid");
        assertEq(e.aliceGot(), 0, "aliceGot written");
        assertEq(e.bobGot(), 0, "bobGot written");
        assertEq(e.dilutedAway(), 0, "dilution recorded");

        // Same deposit path the exploit uses, without the PoC's buggy-value checks:
        // Alice holds 100% of prior stake and receives the 5e18 tax (minus 1 wei dust).
        token.mint(address(alice), SEED + ALICE_VAL);
        alice.seed(SEED);
        alice.add(ALICE_VAL);
        token.mint(address(bob), BOB_VAL + TAX);
        bob.addSingle(BOB_VAL);

        assertEq(closure.valueStaked(), SEED + ALICE_VAL + BOB_VAL, "staked after bob");
        assertEq(closure.pendingEarnings(address(alice)), FAIR_ALICE, "alice fair tax");
        assertEq(closure.pendingEarnings(address(bob)), 0, "bob earned own tax");
        assertEq(closure.taxHeld(), TAX, "tax reserved");

        uint256 collected = alice.collect();
        assertEq(collected, FAIR_ALICE, "alice collected fair tax");
        assertEq(token.balanceOf(address(alice)), FAIR_ALICE, "alice token balance");
        assertEq(bob.collect(), 0, "bob collected tax");
        assertEq(closure.taxHeld(), TAX - FAIR_ALICE, "rounding dust remains");
    }

    /// Honest seed, proportional add, single-sided add, and collect still work.
    function test_patched_taxAndStakeStillWork() public {
        MockERC20 token = new MockERC20();
        Closure closure = new Closure(token, TAX_BPS);
        LP alice = new LP(closure);
        LP bob = new LP(closure);

        token.mint(address(alice), SEED + ALICE_VAL);
        alice.seed(SEED);
        assertEq(closure.valueStaked(), SEED, "seed stake");
        assertEq(closure.valueOf(address(alice)), SEED, "seed credit");

        alice.add(ALICE_VAL);
        assertEq(closure.valueStaked(), SEED + ALICE_VAL, "add stake");
        assertEq(closure.pendingEarnings(address(alice)), 0, "no tax yet");

        token.mint(address(bob), BOB_VAL + TAX);
        uint256 tax = bob.addSingle(BOB_VAL);
        assertEq(tax, TAX, "1% tax");
        assertEq(closure.valueOf(address(bob)), BOB_VAL, "bob credited");
        assertEq(closure.valueStaked(), SEED + ALICE_VAL + BOB_VAL, "total stake");
        assertEq(closure.pendingEarnings(address(alice)), FAIR_ALICE, "prior LP tax");
        assertEq(closure.pendingEarnings(address(bob)), 0, "entrant earns later tax only");

        uint256 aliceBefore = token.balanceOf(address(alice));
        assertEq(alice.collect(), FAIR_ALICE, "collect pays prior LP");
        assertEq(token.balanceOf(address(alice)), aliceBefore + FAIR_ALICE, "alice received tax");
        assertEq(token.balanceOf(address(closure)), BOB_VAL + SEED + ALICE_VAL + (TAX - FAIR_ALICE), "closure holds stake plus dust");
    }
}
