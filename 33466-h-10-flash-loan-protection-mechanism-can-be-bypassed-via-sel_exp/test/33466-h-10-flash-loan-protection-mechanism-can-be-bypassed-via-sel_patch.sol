// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultManagerV2.liquidate sets
// idToBlockOfLastDeposit[to] = block.number before vault.move(), as DYAD did in commit
// 39c8994 ("add flash loan protection for liquidatios"). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/33466-h-10-flash-loan-protection-mechanism-can-be-bypassed-via-sel.sol";

// Patch verification for finding 33466 (DYAD H-10, flash-loan guard bypassed via
// self-liquidation). The control (the bypass works on the original code) is the PoC's own
// test, test/33466-h-10-flash-loan-protection-mechanism-can-be-bypassed-via-sel_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding33466PatchTest is Test {
    uint256 internal constant A = 1;
    uint256 internal constant B = 2;

    /// Same Exploit, same run, patched manager: liquidate(A, B) now marks B with this
    /// block, so the run's check that B's marker was left stale fails and the whole
    /// round trip is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockWeth weth = e.weth();
        Vault vault = e.vault();
        VaultManagerV2 manager = e.manager();

        vm.expectRevert(bytes("harm precondition: B's guard marker was never refreshed"));
        e.run();

        // Nothing came back out of the system in this block.
        assertEq(weth.balanceOf(address(e)), 0, "no flash-loaned WETH recovered");
        assertEq(vault.balanceOf(B), 0, "B untouched (run rolled back)");
        assertEq(manager.idToBlockOfLastDeposit(B), 0, "B never marked (run rolled back)");
    }

    /// The attack's steps without the Exploit's own precondition check: deposit into A,
    /// self-liquidate A into B, then withdraw from B in the same block. The patched guard
    /// now reverts the withdrawal with DepositedInSameBlock and the funds stay in B.
    function test_patched_sameBlockWithdrawAfterLiquidationReverts() public {
        Exploit e = new Exploit(); // wiring only: MockWeth, Vault, VaultManagerV2
        MockWeth weth = e.weth();
        Vault vault = e.vault();
        VaultManagerV2 manager = e.manager();

        weth.mint(address(this), 1 ether);
        manager.deposit(A, 1 ether);

        vm.expectRevert(bytes("DepositedInSameBlock"));
        manager.withdraw(A, 1 ether, address(this));

        manager.setLiquidatable(A, true);
        manager.liquidate(A, B);
        assertEq(vault.balanceOf(B), 1 ether, "B received A's collateral");
        assertEq(manager.idToBlockOfLastDeposit(B), block.number, "fix: B marked like a deposit");

        vm.expectRevert(bytes("DepositedInSameBlock"));
        manager.withdraw(B, 1 ether, address(this));

        assertEq(vault.balanceOf(B), 1 ether, "collateral stays in B");
        assertEq(weth.balanceOf(address(this)), 0, "no same-block round trip");
        assertEq(weth.balanceOf(address(vault)), 1 ether, "vault still holds the 1 WETH");
    }

    /// Honest flows still work on the patched manager: a liquidator can withdraw the
    /// collateral it received in the next block, and an ordinary deposit can be
    /// withdrawn in a later block.
    function test_patched_liquidationProceedsWithdrawableNextBlock() public {
        Exploit e = new Exploit();
        MockWeth weth = e.weth();
        Vault vault = e.vault();
        VaultManagerV2 manager = e.manager();

        // Position A was funded in an earlier block and becomes liquidatable later.
        weth.mint(address(this), 1 ether);
        manager.deposit(A, 1 ether);
        vm.roll(block.number + 1);
        manager.setLiquidatable(A, true);
        manager.liquidate(A, B);
        assertEq(vault.balanceOf(A), 0, "A emptied");
        assertEq(vault.balanceOf(B), 1 ether, "liquidator note B credited");

        // Next block: the liquidator withdraws the collateral it received.
        vm.roll(block.number + 1);
        manager.withdraw(B, 1 ether, address(this));
        assertEq(weth.balanceOf(address(this)), 1 ether, "liquidator receives the collateral");
        assertEq(vault.balanceOf(B), 0, "B emptied");
        assertEq(weth.balanceOf(address(vault)), 0, "vault paid out");

        // Plain deposit -> withdraw in a later block is unchanged.
        uint256 id = 7;
        manager.deposit(id, 0.4 ether);
        vm.roll(block.number + 1);
        manager.withdraw(id, 0.4 ether, address(this));
        assertEq(weth.balanceOf(address(this)), 1 ether, "deposit returned");
        assertEq(vault.balanceOf(id), 0, "note empty");
    }
}
