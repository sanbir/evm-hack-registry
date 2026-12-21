// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): redeem locks shares
// instead of burning them, so they stay in activeShares and the fee is charged,
// as Mellow shipped in flexible-vaults PR #29 (lockSharesOf at redeem, burn later
// in _handleReport). Everything else is the same Exploit and the same run().
import "../patch/src/test/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and.sol";

// Patch verification for finding 62111 (RedeemQueue burns shares before vault fees accrue).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62111-h-6-redeems-through-redeemqueue-avoid-paying-management-and_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62111PatchTest is Test {
    /// Same attack, patched redeem: 100 shares stay in activeShares and the 10-share
    /// fee is charged, so the exploit's require(harmed, "fee charged") reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.activeShares(), 1000, "setup: active shares");
        assertEq(e.burned(), 0, "setup: nothing burned");
        assertEq(e.feesPaid(), 0, "setup: no fee yet");

        vm.expectRevert(bytes("fee charged"));
        e.run();

        // The run was rolled back: shares were not burned and no fee-free redeem stuck.
        assertEq(e.activeShares(), 1000, "active shares rolled back");
        assertEq(e.burned(), 0, "burn rolled back");
        assertEq(e.feesPaid(), 0, "fee write rolled back");
        assertFalse(e.harmed(), "harm flag rolled back");

        // Replay the same 100-share redeem without the exploit's require.
        Exploit e2 = new Exploit();
        e2.redeem(100);
        assertEq(e2.activeShares(), 1000, "locked shares stay in activeShares");
        assertEq(e2.burned(), 0, "shares not burned at redeem");
        assertEq(e2.feesPaid(), 10, "10 percent fee charged");
        assertFalse(e2.feesPaid() < 10, "fee is not skipped");
        console2.log("patched redeem 100: activeShares", e2.activeShares());
        console2.log("patched redeem 100: feesPaid", e2.feesPaid());
        console2.log("patched redeem 100: burned", e2.burned());
    }

    /// An honest redeem still records the request: shares stay counted, the 10 percent
    /// fee is charged for that size, and a later redeem updates the fee the same way.
    function test_patched_redeemKeepsSharesAndChargesFee() public {
        Exploit e = new Exploit();

        e.redeem(100);
        assertEq(e.activeShares(), 1000, "100-share redeem leaves activeShares");
        assertEq(e.burned(), 0, "100-share redeem does not burn");
        assertEq(e.feesPaid(), 10, "fee on 100 shares");

        e.redeem(250);
        assertEq(e.activeShares(), 1000, "later redeem still leaves activeShares");
        assertEq(e.burned(), 0, "later redeem still does not burn");
        assertEq(e.feesPaid(), 25, "fee on 250 shares");
        assertEq(e.activeShares(), 1000, "honest redeem keeps the fee base");
    }
}
