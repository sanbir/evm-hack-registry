// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LenderCommitmentGroupShares
// ._afterTokenTransfer resets the prepared burn only when amount > 0, as Teller
// shipped in teller-protocol-v2-audit-2024 PR #76. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/44213-h-1-lender-group-members-can-be-prevented-from-burning-their.sol";

// Patch verification for finding 44213 (zero-value transferFrom clears a prepared burn).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44213-h-1-lender-group-members-can-be-prevented-from-burning-their_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44213PatchTest is Test {
    /// Same attack, patched shares: the 0-value transferFrom still succeeds, but the
    /// hook leaves the prepared burn alone, so the exploit's check that the prepare
    /// was cleared reverts and the victim can still burn.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        address victim = e.victim();
        LenderCommitmentGroupShares shares = e.shares();
        ERC20 underlying = e.underlying();

        vm.expectRevert(bytes("prepared amount cleared"));
        e.run();

        // Constructor state survives the reverted run: the prepare is intact.
        assertEq(shares.poolSharesPreparedToWithdrawForLender(victim), 100 ether, "prepare kept");
        assertEq(shares.poolSharesPreparedTimestamp(victim), 0, "delay timestamp kept");
        assertEq(shares.balanceOf(victim), 100 ether, "share balance unchanged");
        assertEq(underlying.balanceOf(address(shares)), 100 ether, "group still holds the deposit");
        assertEq(underlying.balanceOf(victim), 0, "victim not yet paid");

        // The same prepared burn the attack tried to lock now pays out.
        vm.warp(30 days);
        vm.prank(address(e));
        shares.burn(victim, 100 ether);
        assertEq(underlying.balanceOf(victim), 100 ether, "victim is paid");
        assertEq(underlying.balanceOf(address(shares)), 0, "group no longer holds the deposit");
        assertEq(shares.balanceOf(victim), 0, "shares burned");
    }

    /// Honest flow: a 0-value transferFrom still succeeds and does not restart the
    /// delay; after the delay the owner burn pays the 100 underlying. A later
    /// nonzero share move still clears a fresh prepare, as the hook intends.
    function test_patched_zeroTransferLeavesPrepareAndBurnPays() public {
        ERC20 underlying = new ERC20();
        address victim = address(0xBEEF);
        LenderCommitmentGroupShares shares = new LenderCommitmentGroupShares(underlying, victim);
        underlying.mint(address(shares), 100 ether);

        assertTrue(shares.transferFrom(victim, victim, 0), "zero transferFrom still succeeds");
        assertEq(shares.poolSharesPreparedToWithdrawForLender(victim), 100 ether, "prepare kept");
        assertEq(shares.poolSharesPreparedTimestamp(victim), 0, "timestamp kept");
        assertEq(shares.balanceOf(victim), 100 ether, "no shares moved");

        vm.warp(30 days);
        shares.burn(victim, 100 ether);
        assertEq(underlying.balanceOf(victim), 100 ether, "victim is paid");
        assertEq(underlying.balanceOf(address(shares)), 0, "group emptied");
        assertEq(shares.balanceOf(victim), 0, "shares burned");
    }
}
