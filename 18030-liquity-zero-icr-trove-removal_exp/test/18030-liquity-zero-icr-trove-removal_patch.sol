// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SortedTroves.reInsert requires a
// non-zero ICR and always reinserts the node it removed, the fix Liquity shipped for
// TOB-LQT-013 (liquity/dev commit df289a9). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/18030-liquity-zero-icr-trove-removal.sol";

// Patch verification for finding 18030 (zero-ICR reInsert removes a trove from SortedTroves).
// The control (the trove is stranded on the original code) is the PoC's own test,
// test/18030-liquity-zero-icr-trove-removal_exp.sol.
//
// Run offline: forge test --offline -vv
contract ZeroIcrSortedTrovePatchTest is Test {
    /// Same run, patched SortedTroves: the zero-ICR reInsert reverts, so the trove is never
    /// dropped from the list and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        SortedTroves sorted = exploit.sorted();

        vm.expectRevert(bytes("SortedTroves: ICR must be positive"));
        exploit.run();

        // Nothing of the stranding happened: no blocked collateral call, no confirmed harm.
        assertFalse(exploit.confirmed(), "harm not confirmed");
        assertFalse(exploit.blocked(), "no collateral call was blocked");

        // The same state the run builds (an open trove, then a zero-ICR reInsert) keeps the
        // trove in the list, and the collateral operation that used to revert succeeds.
        sorted.open(address(exploit));
        vm.expectRevert(bytes("SortedTroves: ICR must be positive"));
        sorted.reInsert(address(exploit), 0, 0, address(0), address(0));
        assertTrue(sorted.contains(address(exploit)), "trove still in the sorted list");
        exploit.addCollateral(); // reverted with "sorted trove missing" on the original code
    }

    /// The patched list still works for honest troves: a positive-ICR reInsert keeps the
    /// node, collateral can be added afterwards, and reInsert of an unknown id still reverts.
    function test_patched_reInsertWithPositiveIcrKeepsTrove() public {
        SortedTroves sorted = new SortedTroves();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");

        sorted.open(alice);
        sorted.reInsert(alice, 150e16, 2000e18, address(0), address(0));
        assertTrue(sorted.contains(alice), "reinserted with ICR 150%");
        sorted.reInsert(alice, 1, 1e18, address(0), address(0));
        assertTrue(sorted.contains(alice), "reinserted with the smallest positive ICR");
        sorted.addColl(alice);

        assertFalse(sorted.contains(bob), "bob never opened");
        vm.expectRevert(bytes("missing"));
        sorted.reInsert(bob, 150e16, 2000e18, address(0), address(0));
    }
}
