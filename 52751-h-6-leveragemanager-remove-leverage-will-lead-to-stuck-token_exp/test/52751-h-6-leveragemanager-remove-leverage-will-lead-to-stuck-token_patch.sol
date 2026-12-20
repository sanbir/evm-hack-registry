// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): removeLeverage adds the
// swap's borrowed-token output to pairedAmtReceived before computing the leftover,
// as Peapods shipped in commit 5289585. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
// LeverageManagerFixed is left unchanged.
import "../patch/src/test/52751-h-6-leveragemanager-remove-leverage-will-lead-to-stuck-token.sol";

// Patch verification for finding 52751 (removeLeverage leaves the slippage surplus stuck).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52751-h-6-leveragemanager-remove-leverage-will-lead-to-stuck-token_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding52751PatchTest is Test {
    /// Same Exploit, patched manager: the minOut-95 swap still delivers 95, but the
    /// 75 surplus is returned, so the run's check that 75 stayed in the manager reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token borrowToken = e.borrowToken();
        LeverageManager manager = e.manager();

        vm.expectRevert(bytes("stuck"));
        e.run();

        // The run was rolled back: nothing minted, nothing stuck, flash unpaid.
        assertEq(e.stuck(), 0, "stuck not recorded");
        assertEq(e.userBorrow(), 0, "userBorrow not recorded");
        assertEq(borrowToken.balanceOf(address(manager)), 0, "manager empty after revert");
        assertEq(borrowToken.balanceOf(e.FLASH()), 0, "flash unpaid after revert");

        // Replay the same removeLeverage against the patched manager: the 75 surplus
        // is returned and the manager keeps none of it.
        Token pod = e.pod();
        Dex dex = e.dex();
        pod.mint(address(this), 100 ether);
        borrowToken.mint(address(this), 100 ether);
        borrowToken.mint(address(dex), 95 ether);
        pod.approve(address(manager), 100 ether);
        borrowToken.approve(address(manager), 100 ether);

        (uint256 podsLeft, uint256 returned) =
            manager.removeLeverage(1, 100 ether, 100 ether, 120 ether, 95 ether);

        assertEq(returned, 75 ether, "returned 75");
        assertEq(podsLeft, 5 ether, "5 pTKN left after swapping 95");
        assertEq(borrowToken.balanceOf(address(this)), 75 ether, "user holds 75");
        assertEq(borrowToken.balanceOf(address(manager)), 0, "manager empty");
        assertEq(borrowToken.balanceOf(e.FLASH()), 120 ether, "flash repaid");
        assertEq(pod.balanceOf(address(this)), 5 ether, "unused pods returned");
        assertEq(pod.balanceOf(address(manager)), 0, "no pods left in manager");

        console2.log("patched returned borrow", returned);
        console2.log("manager borrow after patched remove", borrowToken.balanceOf(address(manager)));
        console2.log("user borrow after patched remove", borrowToken.balanceOf(address(this)));
    }

    /// Honest removeLeverage still works: with minOut 0 the swap asks only for the
    /// 20 token shortfall, leftover is 0, and unused pods come back. With minOut 95
    /// the 75 surplus is paid to the caller.
    function test_patched_removeLeverageReturnsLeftoverAndPods() public {
        Token pod = new Token("pTKN");
        Token borrowToken = new Token("BORROW");
        Dex dex = new Dex(borrowToken);
        pod.setDex(address(dex));
        address flash = address(0xF1A5);
        LeverageManager manager = new LeverageManager(pod, borrowToken, dex, flash);

        pod.mint(address(this), 100 ether);
        borrowToken.mint(address(this), 100 ether);
        borrowToken.mint(address(dex), 20 ether);
        pod.approve(address(manager), 100 ether);
        borrowToken.approve(address(manager), 100 ether);

        (uint256 podsLeft, uint256 leftover) =
            manager.removeLeverage(1, 100 ether, 100 ether, 120 ether, 0);

        assertEq(leftover, 0, "exact shortfall: no leftover");
        assertEq(podsLeft, 80 ether, "80 pods unused");
        assertEq(borrowToken.balanceOf(address(this)), 0, "user holds no borrow");
        assertEq(borrowToken.balanceOf(flash), 120 ether, "flash repaid");
        assertEq(borrowToken.balanceOf(address(manager)), 0, "manager empty");
        assertEq(pod.balanceOf(address(this)), 80 ether, "unused pods returned");

        Token pod2 = new Token("pTKN");
        Token borrow2 = new Token("BORROW");
        Dex dex2 = new Dex(borrow2);
        pod2.setDex(address(dex2));
        address flash2 = address(0xF1A6);
        LeverageManager manager2 = new LeverageManager(pod2, borrow2, dex2, flash2);

        pod2.mint(address(this), 100 ether);
        borrow2.mint(address(this), 100 ether);
        borrow2.mint(address(dex2), 95 ether);
        pod2.approve(address(manager2), 100 ether);
        borrow2.approve(address(manager2), 100 ether);

        (uint256 podsLeft2, uint256 leftover2) =
            manager2.removeLeverage(1, 100 ether, 100 ether, 120 ether, 95 ether);

        assertEq(leftover2, 75 ether, "minOut 95 returns 75");
        assertEq(podsLeft2, 5 ether, "5 pods unused");
        assertEq(borrow2.balanceOf(address(this)), 75 ether, "user holds 75");
        assertEq(borrow2.balanceOf(address(manager2)), 0, "manager empty");
        assertEq(borrow2.balanceOf(flash2), 120 ether, "flash repaid");
        assertEq(pod2.balanceOf(address(this)), 5 ether, "unused pods returned");
    }
}
