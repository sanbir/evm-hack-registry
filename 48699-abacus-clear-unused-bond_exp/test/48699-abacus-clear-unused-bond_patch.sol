// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff). The reduced model gains the
// CreditBonds accounting it collapsed (per-epoch credit totals, bond / sendToVault /
// clearUnusedBond) with Abacus's fix applied: sendToVault decrements the spent bond's epoch
// total, so clearUnusedBond pays out only credit that was never spent. The Exploit and the
// attack it runs are byte-for-byte the vulnerable file's.
import "../patch/src/test/48699-abacus-clear-unused-bond.sol";

// Patch verification for finding 48699 (Abacus CreditBonds: clearUnusedBond clears used and
// unused bonds because sendToVault never decremented totalCreditPerEpoch).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48699-abacus-clear-unused-bond_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48699PatchTest is Test {
    /// Same attack, patched contract: clearing the ended epoch 1 (whose 100 credit user A
    /// already spent) pays out nothing, so user B's 100 credit bought in epoch 2 stays backed
    /// and B can still pay with it.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();
        assertEq(v.currentEpoch(), 3, "epoch 3");
        assertEq(v.creditsBonds(), 100, "100 held for user B's bond");
        assertEq(v.totalCreditPerEpoch(1), 0, "epoch 1 total excludes A's spent bond");
        assertEq(v.totalCreditPerEpoch(2), 100, "epoch 2 total = B's bond");

        e.attack();

        assertFalse(e.success(), "credit pool not drained");
        assertEq(v.creditsBonds(), 100, "B's 100 still held");
        assertTrue(v.epochCleared(1), "epoch 1 cleared");
        console2.log("patched: creditsBonds after clearUnusedBond =", v.creditsBonds());

        // User B pays with the bond in epoch 3: works, and spends exactly the 100 that was left.
        v.sendToVault(100);
        assertEq(v.creditsBonds(), 0, "B spent the full 100");
        assertEq(v.totalCreditPerEpoch(2), 0, "epoch 2 total reduced by the spend");
    }

    /// Honest flow: the epoch's unspent remainder is still cleared, exactly once, and the
    /// contract's holdings always equal the credit that is still outstanding.
    function test_patched_clearUnusedBondPaysOnlyUnusedCredit() public {
        Vulnerable v = new Vulnerable(); // epoch 3, B holds an unspent 100 from epoch 2

        v.bond(50); // epoch 3 bond
        assertEq(v.creditsBonds(), 150);

        v.advanceEpoch(); // epoch 4: epoch-3 bonds are spendable, epoch 2 can be cleared
        v.sendToVault(30);
        assertEq(v.totalCreditPerEpoch(3), 20, "30 of the epoch-3 50 spent");
        assertEq(v.creditsBonds(), 120);

        v.clearUnusedBond(); // epoch 2: B never spent the 100 -> cleared
        assertEq(v.creditsBonds(), 20, "only the unused 100 left");
        vm.expectRevert(bytes("epoch already cleared"));
        v.clearUnusedBond();

        v.advanceEpoch(); // epoch 5
        v.clearUnusedBond(); // epoch 3: the unused 20
        assertEq(v.creditsBonds(), 0, "holdings match outstanding credit");
        assertEq(v.totalCreditPerEpoch(3), 0);
    }
}
