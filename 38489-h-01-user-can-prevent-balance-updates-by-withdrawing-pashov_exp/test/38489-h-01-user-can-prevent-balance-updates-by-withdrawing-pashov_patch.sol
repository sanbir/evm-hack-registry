// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NativeVault.finishWithdraw
// subtracts the paid amount from creditedNodeETH right after node.withdraw, the fix Karak
// shipped (finishWithdrawal decreases withdrawableCreditedNodeETH by the withdrawn assets).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/38489-h-01-user-can-prevent-balance-updates-by-withdrawing-pashov.sol";

// Patch verification for finding 38489 (finishWithdraw leaves creditedNodeETH stale, so the
// next snapshot underflows). The control (the snapshot is bricked on the original code) is the
// PoC's own test, test/38489-h-01-user-can-prevent-balance-updates-by-withdrawing-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38489PatchTest is Test {
    /// Same run, patched vault: the withdraw lowers creditedNodeETH to 0, so the exploit's
    /// check that credit is stuck at 8 ETH fails and the run is rolled back. Replaying the
    /// same state by hand, the snapshot that the bug blocked now completes.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Eth eth = e.eth();
        Node node = e.node();
        NativeVault vault = e.vault();

        vm.expectRevert(bytes("credited stuck"));
        e.run();

        // The whole run was rolled back: nothing paid, no credit, no slash queued.
        assertEq(eth.balanceOf(address(e)), 0, "nothing paid");
        assertEq(eth.balanceOf(address(node)), 0, "mint rolled back");
        assertEq(vault.creditedNodeETH(), 0, "no credit");

        // The same steps the exploit takes, on the patched vault.
        vm.startPrank(address(e));
        eth.mint(address(node), 10 ether);
        vm.stopPrank();
        vault.credit(8 ether);
        vault.queueSlash(4 ether);
        vault.finishWithdraw(address(this), 8 ether);
        assertEq(eth.balanceOf(address(this)), 8 ether, "withdrawal paid");
        assertEq(vault.creditedNodeETH(), 0, "credit follows the payment");
        assertEq(eth.balanceOf(address(node)), 2 ether, "node holds 2");

        // The balance update the bug blocked: 2 - 0, no underflow.
        uint256 unattributed = vault.startSnapshot();
        assertEq(unattributed, 2 ether, "snapshot returns the 2 ETH still in the node");
        console2.log("patched snapshot nodeBalanceWei");
        console2.log(unattributed);
    }

    /// An honest partial withdrawal keeps credit equal to what is left, so the next snapshot
    /// completes and applies the queued slash against the remaining credit.
    function test_patched_partialWithdrawThenSnapshotAppliesSlash() public {
        Eth eth = new Eth();
        Node node = new Node(eth);
        NativeVault vault = new NativeVault(eth, node);
        eth.mint(address(node), 10 ether);
        vault.credit(8 ether);
        vault.queueSlash(4 ether);

        vault.finishWithdraw(address(this), 4 ether);
        assertEq(eth.balanceOf(address(this)), 4 ether, "paid 4");
        assertEq(vault.creditedNodeETH(), 4 ether, "credit 8 - 4");
        assertEq(eth.balanceOf(address(node)), 6 ether, "node 10 - 4");

        uint256 unattributed = vault.startSnapshot();
        assertEq(unattributed, 2 ether, "6 held - 4 credited");
        assertEq(vault.pendingSlash(), 0, "slash applied");
        assertEq(vault.creditedNodeETH(), 0, "credit 4 - 4 slash");
    }

    /// Withdrawing more than is credited is no longer possible: the credit subtraction
    /// reverts instead of leaving credit above the node balance.
    function test_patched_withdrawAboveCreditReverts() public {
        Eth eth = new Eth();
        Node node = new Node(eth);
        NativeVault vault = new NativeVault(eth, node);
        eth.mint(address(node), 10 ether);
        vault.credit(8 ether);

        vm.expectRevert(stdError.arithmeticError);
        vault.finishWithdraw(address(this), 9 ether);
        assertEq(eth.balanceOf(address(node)), 10 ether, "node untouched");
        assertEq(vault.creditedNodeETH(), 8 ether, "credit untouched");
    }
}
