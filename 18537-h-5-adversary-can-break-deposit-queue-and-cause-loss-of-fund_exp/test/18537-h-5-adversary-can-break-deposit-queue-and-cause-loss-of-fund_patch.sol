// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Carousel._mint no longer
// calls _doSafeTransferAcceptanceCheck, the fix Y2K shipped in its custom ERC1155
// (Earthquake PR #124). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/18537-h-5-adversary-can-break-deposit-queue-and-cause-loss-of-fund.sol";

// Patch verification for finding 18537 (a reverting ERC1155 receiver freezes the
// Carousel deposit queue). The control (the queue freezes on the original code) is the
// PoC's own test, test/18537-h-5-adversary-can-break-deposit-queue-and-cause-loss-of-fund_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18537PatchTest is Test {
    /// Same run, patched Carousel: the relayer's mint no longer calls the attacker's
    /// reverting hook, so the queue clears and the user is paid. The exploit's check
    /// that the queue reverted fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        Carousel vault = e.vault();
        User user = e.user();
        Reverter attacker = e.attacker();

        vm.expectRevert(bytes("queue did not revert"));
        e.run();

        // Replay the same steps of run() one by one on the same patched vault.
        asset.mint(address(user), 100 ether);
        asset.mint(address(attacker), 1 ether);
        user.deposit(vault, asset, 100 ether);
        attacker.deposit(vault, asset, 1 ether);
        assertEq(vault.queueLength(), 2, "user then attacker, attacker is the tail");

        vault.mintDepositInQueue(2); // does not revert

        assertEq(vault.queueLength(), 0, "both items popped");
        assertEq(vault.shares(address(user)), 100 ether, "user was minted 100e18");
        assertEq(vault.shares(address(attacker)), 1 ether, "attacker was minted its 1e18");
        user.pull(vault, 100 ether);
        assertEq(asset.balanceOf(address(user)), 100 ether, "user withdrew its 100e18");
        assertEq(asset.balanceOf(address(vault)), 1 ether, "only the attacker's deposit is left");
        console2.log("user withdrew (wei)");
        console2.log(asset.balanceOf(address(user)));
    }

    /// The patched queue still works for honest depositors: FILO order, partial batches,
    /// shares equal to assets, and withdrawals pay out.
    function test_patched_queueMintsFiloAndPaysOut() public {
        Asset asset = new Asset();
        Carousel vault = new Carousel(asset);
        User a = new User();
        User b = new User();
        User c = new User();
        asset.mint(address(a), 10 ether);
        asset.mint(address(b), 20 ether);
        asset.mint(address(c), 30 ether);
        a.deposit(vault, asset, 10 ether);
        b.deposit(vault, asset, 20 ether);
        c.deposit(vault, asset, 30 ether);
        assertEq(vault.queueLength(), 3, "three queued");
        assertEq(asset.balanceOf(address(vault)), 60 ether, "vault holds the deposits");

        // One operation mints only the tail (the last depositor).
        vault.mintDepositInQueue(1);
        assertEq(vault.queueLength(), 2, "one popped");
        assertEq(vault.shares(address(c)), 30 ether, "tail minted first");
        assertEq(vault.shares(address(a)), 0, "head still queued");
        assertEq(vault.shares(address(b)), 0, "middle still queued");

        // More operations than items are capped at the queue length.
        vault.mintDepositInQueue(5);
        assertEq(vault.queueLength(), 0, "queue empty");
        assertEq(vault.shares(address(a)), 10 ether, "a minted");
        assertEq(vault.shares(address(b)), 20 ether, "b minted");

        vm.expectRevert(bytes("empty"));
        vault.mintDepositInQueue(1);

        a.pull(vault, 10 ether);
        b.pull(vault, 20 ether);
        c.pull(vault, 30 ether);
        assertEq(asset.balanceOf(address(a)), 10 ether, "a paid");
        assertEq(asset.balanceOf(address(b)), 20 ether, "b paid");
        assertEq(asset.balanceOf(address(c)), 30 ether, "c paid");
        assertEq(asset.balanceOf(address(vault)), 0, "vault empty");

        vm.expectRevert(bytes("no shares"));
        a.pull(vault, 1);
    }
}
