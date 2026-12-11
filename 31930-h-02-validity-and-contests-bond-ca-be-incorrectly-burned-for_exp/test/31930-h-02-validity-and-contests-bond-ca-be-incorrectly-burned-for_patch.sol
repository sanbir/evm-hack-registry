// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): when a guardian
// (top-tier) proof re-proves a parent that already has a prover on record,
// TaikoL1.proveBlock() first pays that prover's validity bond back, as the
// Code4rena 2024-03-taiko H-02 (#266) recommendation lets the guardian do.
// Everything else is the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/31930-h-02-validity-and-contests-bond-ca-be-incorrectly-burned-for.sol";

// Patch verification for finding 31930 (validity bond burned for the correct,
// ultimately verified transition). The control (the attack succeeds on the
// original code) is the PoC's own test,
// test/31930-h-02-validity-and-contests-bond-ca-be-incorrectly-burned-for_exp.sol.
//
// Run offline: forge test --offline -vv
contract ValidityBondPatchTest is Test {
    uint96 constant BOND = 1000 ether;

    /// Same attack, patched TaikoL1: the guardian's re-prove refunds Bob's
    /// 1000 TKO, so run()'s assertion that Bob lost his bond fails and the run
    /// reverts. Nothing is left frozen in TaikoL1.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        MockTko tko = exp.tko();
        TaikoL1 l1 = exp.l1();
        address bob = address(exp.bob());

        vm.expectRevert(bytes("harm: bob permanently lost his validity bond"));
        exp.run();

        // The run was rolled back: Bob still holds his bond, the contract holds
        // only the pre-escrowed liveness bond, the record was never written.
        assertEq(tko.balanceOf(bob), BOND, "bob keeps his bond");
        assertEq(tko.balanceOf(address(l1)), l1.LIVENESS_BOND(), "no bond frozen in TaikoL1");

        // The same three steps, driven directly (no rollback): Bob ends with his
        // full bond back and TaikoL1 ends empty.
        Actor guardian = exp.guardian();
        exp.bob().proveBlock(l1, exp.PARENT(), exp.TIER_SGX(), BOND);
        assertEq(tko.balanceOf(bob), 0, "bond posted");
        guardian.proveBlock(l1, exp.PARENT(), exp.TIER_GUARDIAN(), 0);
        assertEq(tko.balanceOf(bob), BOND, "guardian confirmation refunds bob");
        l1.verifyBlock(exp.PARENT());
        assertEq(tko.balanceOf(bob), BOND, "bob recovered his 1000 TKO");
        assertEq(tko.balanceOf(address(guardian)), l1.LIVENESS_BOND(), "guardian gets the liveness bond");
        assertEq(tko.balanceOf(address(l1)), 0, "nothing left frozen in TaikoL1");
    }

    /// A transition proved once and verified without any override still refunds
    /// the prover's bond plus the liveness bond, exactly as before.
    function test_patched_soloProveAndVerifyRefundsProver() public {
        MockTko tko = new MockTko();
        TaikoL1 l1 = new TaikoL1(tko);
        Actor bob = new Actor();
        tko.mint(address(bob), BOND);
        tko.mint(address(l1), l1.LIVENESS_BOND());
        bytes32 parent = keccak256("solo-parent");

        bob.proveBlock(l1, parent, 100, BOND);
        assertEq(tko.balanceOf(address(bob)), 0, "bond posted");
        l1.verifyBlock(parent);
        assertEq(tko.balanceOf(address(bob)), uint256(BOND) + l1.LIVENESS_BOND(), "bond + liveness refunded");
        assertEq(tko.balanceOf(address(l1)), 0, "nothing left in TaikoL1");
    }

    /// A non-guardian higher-tier override is unchanged: the guardian refund is
    /// the only new path, so an overridden lower-tier prover is not refunded by
    /// an ordinary prover and the new prover's bond is what verifyBlock pays.
    function test_patched_nonGuardianOverrideUnchanged() public {
        MockTko tko = new MockTko();
        TaikoL1 l1 = new TaikoL1(tko);
        Actor bob = new Actor();
        Actor alice = new Actor();
        tko.mint(address(bob), BOND);
        tko.mint(address(alice), 2 * BOND);
        tko.mint(address(l1), l1.LIVENESS_BOND());
        bytes32 parent = keccak256("override-parent");

        bob.proveBlock(l1, parent, 100, BOND);
        alice.proveBlock(l1, parent, 200, 2 * BOND);
        assertEq(tko.balanceOf(address(bob)), 0, "no refund from a non-guardian override");

        l1.verifyBlock(parent);
        assertEq(tko.balanceOf(address(alice)), 2 * uint256(BOND) + l1.LIVENESS_BOND(), "alice refunded");
        (, , , address prover, uint16 tier) = l1.transitions(parent);
        assertEq(prover, address(alice), "alice on record");
        assertEq(tier, 200, "tier 200 on record");
    }
}
