// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NativeVault.transferToSlashStore
// caps creditedNodeETH at the ETH left on the node after the slash, the fix Karak shipped in
// NativeVault._transferToSlashStore after the Pashov review. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/38490-h-02-broken-balance-update-if-a-slash-event-happens-pashov-a.sol";

// Patch verification for finding 38490 (slash does not update creditedNodeETH).
// The control (the slash freezes the node's ETH on the original code) is the PoC's own test,
// test/38490-h-02-broken-balance-update-if-a-slash-event-happens-pashov-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38490PatchTest is Test {
    address internal constant RECEIVER = address(0xBEEF);

    /// Same run, patched vault: the slash lowers credit to the 7 ETH left on the node, so the
    /// run's check that credit is stuck at 8 fails. Replaying the same state, the snapshot no
    /// longer underflows and withdrawRemaining moves the 7 ETH out of the node.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Eth eth = e.eth();
        Node node = e.node();
        NativeVault vault = e.vault();

        vm.expectRevert(bytes("credited stuck"));
        e.run();
        assertEq(eth.balanceOf(address(node)), 0, "run rolled back");

        // The same state the run builds: 10 ETH on the node, 8 credited, 3 slashed.
        vm.prank(address(e));
        eth.mint(address(node), 10 ether);
        vault.credit(8 ether);
        vault.transferToSlashStore(3 ether);
        assertEq(eth.balanceOf(address(e.slashStore())), 3 ether, "slash store 3");
        assertEq(eth.balanceOf(address(node)), 7 ether, "node 7");
        assertEq(vault.creditedNodeETH(), 7 ether, "credit capped at the node balance");
        assertLe(vault.creditedNodeETH(), eth.balanceOf(address(node)), "books not short");

        assertEq(vault.startSnapshot(), 0, "snapshot: 7 - 7");
        vault.withdrawRemaining(RECEIVER);
        assertEq(eth.balanceOf(RECEIVER), 7 ether, "the 7 ETH leaves the node");
        assertEq(eth.balanceOf(address(node)), 0, "nothing frozen");
        console2.log("patched credit after the 3 ETH slash", uint256(7 ether));
    }

    /// A slash that only takes unattributed ETH leaves credit alone, and the snapshot still
    /// reports the unattributed remainder.
    function test_patched_slashOfUnattributedEthKeepsCredit() public {
        (Eth eth, Node node, NativeVault vault) = _deploy();
        eth.mint(address(node), 10 ether);
        vault.credit(5 ether);
        vault.transferToSlashStore(3 ether);
        assertEq(eth.balanceOf(address(node)), 7 ether, "node 7");
        assertEq(vault.creditedNodeETH(), 5 ether, "credit unchanged");
        assertEq(vault.startSnapshot(), 2 ether, "7 - 5 unattributed");
        vault.withdrawRemaining(RECEIVER);
        assertEq(eth.balanceOf(RECEIVER), 7 ether, "withdraw pays the node balance");
    }

    /// A slash larger than the credited ETH still goes through: credit drops to what is left
    /// on the node instead of underflowing (credit 2, slash 9 -> credit 1).
    function test_patched_slashLargerThanCreditStillWorks() public {
        (Eth eth, Node node, NativeVault vault) = _deploy();
        eth.mint(address(node), 10 ether);
        vault.credit(2 ether);
        vault.transferToSlashStore(9 ether);
        assertEq(eth.balanceOf(address(node)), 1 ether, "node 1");
        assertEq(vault.creditedNodeETH(), 1 ether, "credit capped at 1");
        assertEq(vault.startSnapshot(), 0, "1 - 1");
        vault.withdrawRemaining(RECEIVER);
        assertEq(eth.balanceOf(RECEIVER), 1 ether, "withdraw pays the last 1 ETH");
    }

    function _deploy() internal returns (Eth eth, Node node, NativeVault vault) {
        eth = new Eth();
        node = new Node(eth);
        vault = new NativeVault(eth, node, new SlashStore(eth));
    }
}
