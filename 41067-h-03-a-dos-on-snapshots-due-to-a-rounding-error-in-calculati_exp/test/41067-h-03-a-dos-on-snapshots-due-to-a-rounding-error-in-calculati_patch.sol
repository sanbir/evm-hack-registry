// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): startSnapshot
// computes slashedAssets only when totalRestakedETH is greater than
// convertToAssets(balanceOf(owner)). That is the guard Karak posted on
// finding 41067. Everything else is the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/41067-h-03-a-dos-on-snapshots-due-to-a-rounding-error-in-calculati.sol";

// Patch verification for finding 41067 (snapshot underflow on ERC4626 rounding).
// The control (the snapshot reverts on the original code) is the PoC's own test,
// test/41067-h-03-a-dos-on-snapshots-due-to-a-rounding-error-in-calculati_exp.sol.
//
// Run offline, from this folder: forge test --offline -vv
contract Karak41067PatchTest is Test {
    /// Same donations, patched vault: startSnapshot returns, the 30 ether cache
    /// stays put, and a retry returns too. run() then reverts on its own require
    /// that the snapshot failed, and that call rolls back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        NativeVaultLike vault = exploit.vault();
        address bob = exploit.bob();

        address bobNode = vault.createNodeAndDeposit(bob, 32 ether);
        vault.slashAssets(2 ether);
        vault.resyncAfterSlash(bobNode);
        assertEq(vault.getNodeTotalRestakedETH(bobNode), 30 ether, "resync cache");
        assertEq(vault.convertToAssets(vault.balanceOf(bob)), 30 ether, "resync conversion");

        vault.createNodeAndDeposit(exploit.attacker1(), 15 wei);
        vault.createNodeAndDeposit(exploit.attacker2(), 15 wei);

        uint256 converted = vault.convertToAssets(vault.balanceOf(bob));
        assertEq(converted, 30 ether + 1, "conversion rounded 1 wei above the cache");
        assertEq(vault.totalAssets(), 30 ether + 30, "two 15-wei donations");
        assertEq(vault.totalSupply(), 32 ether + 30, "30 new shares");
        assertEq(vault.balanceOf(bob), 32 ether, "bob shares");

        vault.startSnapshot(bobNode);
        assertEq(vault.getNodeTotalRestakedETH(bobNode), 30 ether, "snapshot left the cache");
        vault.startSnapshot(bobNode);
        assertEq(vault.getNodeTotalRestakedETH(bobNode), 30 ether, "retry left the cache");
        assertEq(vault.balanceOf(bob), 32 ether, "bob shares unchanged");
        assertEq(vault.totalAssets(), 30 ether + 30, "assets still in the vault");

        Exploit again = new Exploit();
        vm.expectRevert(bytes("harm not demonstrated: Bob's snapshot should revert"));
        again.run();

        assertEq(again.vault().totalAssets(), 0, "reverted run left the vault empty");
        assertEq(again.vault().totalSupply(), 0, "reverted run minted nothing");
        assertEq(again.bobNode(), address(0), "reverted run stored no node");

        console2.log("converted", converted);
        console2.log("cache after snapshot", vault.getNodeTotalRestakedETH(bobNode));
        console2.log("totalAssets", vault.totalAssets());
    }

    /// A real slash still reduces totalRestakedETH to the conversion. A later
    /// 1-wei rounding gap does not revert, and a slash after that gap is applied.
    function test_patched_slashSnapshotStillReducesRestakedEth() public {
        NativeVaultLike vault = new NativeVaultLike();
        address bob = address(new NodeOwner());
        address bobNode = vault.createNodeAndDeposit(bob, 32 ether);
        assertEq(vault.getNodeTotalRestakedETH(bobNode), 32 ether, "initial cache");
        assertEq(vault.convertToAssets(vault.balanceOf(bob)), 32 ether, "initial conversion");

        vault.slashAssets(2 ether);
        vault.startSnapshot(bobNode);
        assertEq(vault.getNodeTotalRestakedETH(bobNode), 30 ether, "2 ETH slash recorded");
        assertEq(vault.convertToAssets(vault.balanceOf(bob)), 30 ether, "conversion matches");

        vault.startSnapshot(bobNode);
        assertEq(vault.getNodeTotalRestakedETH(bobNode), 30 ether, "second snapshot is a no-op");

        vault.createNodeAndDeposit(address(new NodeOwner()), 15 wei);
        vault.createNodeAndDeposit(address(new NodeOwner()), 15 wei);
        assertEq(vault.convertToAssets(vault.balanceOf(bob)), 30 ether + 1, "rounded up by 1 wei");
        vault.startSnapshot(bobNode);
        assertEq(vault.getNodeTotalRestakedETH(bobNode), 30 ether, "rounding gap does not slash");

        vault.slashAssets(1 ether);
        uint256 converted = vault.convertToAssets(vault.balanceOf(bob));
        assertEq(converted, 29000000000000000002, "conversion after the extra slash");
        assertLt(converted, vault.getNodeTotalRestakedETH(bobNode), "cache is above the conversion");
        vault.startSnapshot(bobNode);
        assertEq(vault.getNodeTotalRestakedETH(bobNode), converted, "later slash is applied");
        vault.startSnapshot(bobNode);
        assertEq(vault.getNodeTotalRestakedETH(bobNode), converted, "following snapshot is a no-op");
        assertEq(vault.balanceOf(bob), 32 ether, "bob still holds 32 ether shares");

        console2.log("after 2 ETH slash", uint256(30 ether));
        console2.log("after later slash", converted);
    }
}
