// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeTree.addTakerBorrow records a
// taker borrow on the node's own borrow and then rolls subtreeBorrowedX/Y up the tree
// (leaf = own borrow, parent = own + child's subtree), the fix Ammplify shipped in
// itos-finance/AmmplifyPublic commit 69d545a. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63176-h-10-takers-can-pay-significantly-less-fees-with-makers-losi.sol";

// Patch verification for finding 63176 (Ammplify H-10: subtreeBorrowedX/Y is node-only).
// The control (the parent charge ignores the child's borrow on the original code) is the
// PoC's own test, test/63176-h-10-takers-can-pay-significantly-less-fees-with-makers-losi_exp.sol.
//
// Run offline: forge test --offline -vv
contract AmmplifySubtreeBorrowPatchTest is Test {
    uint256 internal constant RATE_100 = uint256(1) << 64; // 100% in Q64.64

    /// Same run, patched tree: charging at the parent now bills the child's 20561e18 borrow
    /// too, so the exploit's check that it got the short 418e18 charge fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeTree tree = e.tree();

        vm.expectRevert(bytes("buggy charges only parent own"));
        e.run();

        // The run was rolled back: no undercharge was recorded.
        assertEq(e.buggyPaid(), 0, "no short charge recorded");
        assertEq(e.underpaid(), 0, "nothing underpaid");

        // The same borrows the exploit books are now charged in full at the parent.
        tree.addTakerBorrow(true, 418e18, 0, 1e18);
        tree.addTakerBorrow(false, 20561e18, 0, 1000e18);
        uint256 paid = tree.chargeFeesOnParent(RATE_100);
        uint256 correct = tree.correctChargeOnParent(RATE_100);
        assertEq(paid, 418e18 + 20561e18, "parent charge includes the child's borrow");
        assertEq(paid, correct, "charge equals the correct subtree charge");
        assertEq(tree.lastTotalX(), 20979e18, "fee base = own 418 + child 20561");
        console2.log("patched parent charge (1e18 units)", paid / 1e18);
    }

    /// The subtree sums stay exact whatever order the borrows are booked in, and a lone
    /// parent borrow is charged exactly once (no double counting).
    function test_patched_subtreeBorrowsRollUp() public {
        // Parent-only borrow: charged once.
        FeeTree a = new FeeTree();
        a.addTakerBorrow(true, 418e18, 7e18, 1e18);
        assertEq(a.chargeFeesOnParent(RATE_100), 418e18, "parent-only charge");
        (uint256 pSubX, uint256 pSubY, uint256 pOwnX, uint256 pOwnY,) = a.parent();
        assertEq(pSubX, pOwnX, "no child: subtree X = own X");
        assertEq(pSubY, pOwnY, "no child: subtree Y = own Y");

        // Child first, then parent: same sums as parent first, then child.
        FeeTree b = new FeeTree();
        b.addTakerBorrow(false, 20561e18, 3e18, 1000e18);
        b.addTakerBorrow(true, 418e18, 7e18, 1e18);
        (uint256 bSubX, uint256 bSubY,,,) = b.parent();
        (uint256 cSubX, uint256 cSubY, uint256 cOwnX,,) = b.child();
        assertEq(cSubX, cOwnX, "leaf subtree = own");
        assertEq(cSubY, 3e18, "leaf subtree Y");
        assertEq(bSubX, 20979e18, "parent subtree X = own + child");
        assertEq(bSubY, 10e18, "parent subtree Y = own + child");

        // Half rate halves the charge.
        assertEq(b.chargeFeesOnParent(RATE_100 / 2), 20979e18 / 2, "50% rate");
        assertEq(b.correctChargeOnParent(RATE_100 / 2), 20979e18 / 2, "matches correct");
    }
}
