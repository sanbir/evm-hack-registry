// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultEscrow._withdrawFromL1Vault
// sendSpots the spot amount of the rounded perp withdrawal, the fix Blueberry shipped in
// commit a4b1749. Everything else is byte-for-byte the vulnerable file, including
// VaultEscrowFixed, the Exploit, and the run it performs.
import "../patch/src/test/61471-h-03-precision-loss-in-withdrawfroml1vault-can-cause-asset.sol";

// Patch verification for finding 61471 (sendSpot uses the unrounded spot amount).
// The control (sendSpot reverts and the claim stays locked on the original code) is the
// PoC's own test, test/61471-h-03-precision-loss-in-withdrawfroml1vault-can-cause-asset_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61471PatchTest is Test {
    /// Same run, patched escrow: sendSpot pays the scaled 100001100, settle succeeds,
    /// and the PoC's require that the withdraw reverted fails. The successful payout
    /// is rolled back with that revert, so the user is still unpaid in this call.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SpotToken token = e.token();
        L1Write l1 = e.l1();
        VaultEscrow escrow = e.escrow();

        assertEq(token.balanceOf(address(e)), 100001111, "setup: exploit holds the redeem amount");
        assertEq(token.balanceOf(address(l1)), 0, "setup: L1 empty");
        assertEq(token.balanceOf(USER), 0, "setup: user empty");
        assertEq(escrow.claimOf(USER), 0, "setup: no claim");

        vm.expectRevert(bytes("withdraw did not revert"));
        e.run();

        assertEq(token.balanceOf(USER), 0, "user unpaid after the reverted run");
        assertEq(token.balanceOf(address(l1)), 0, "L1 empty after the reverted run");
        assertEq(escrow.claimOf(USER), 0, "claim rolled back with the run");
        assertEq(token.balanceOf(address(e)), 100001111, "exploit still holds the mint");
    }

    /// Honest redeem of the finding's amount: the patched escrow withdraws 1000011
    /// perp units, bridges 100001100, pays the user that fair amount, and clears the claim.
    function test_patched_redeemPaysScaledSpotAmount() public {
        SpotToken token = new SpotToken();
        L1Write l1 = new L1Write(token);
        VaultEscrow escrow = new VaultEscrow(l1);
        token.mint(address(l1), 100001111);
        escrow.requestRedeem(USER, 100001111);

        bool paid = escrow.settle(USER);
        assertTrue(paid, "settle succeeds");
        assertEq(token.balanceOf(USER), 100001100, "fair spot amount paid");
        assertEq(token.balanceOf(address(l1)), 11, "11 units of rounding dust remain");
        assertEq(escrow.claimOf(USER), 0, "claim cleared");
        assertEq(escrow._scaleToSpotDecimals(1000011), 100001100, "scale");

        // An amount already aligned to perp decimals still pays in full.
        SpotToken token2 = new SpotToken();
        L1Write l12 = new L1Write(token2);
        VaultEscrow escrow2 = new VaultEscrow(l12);
        token2.mint(address(l12), 100001100);
        escrow2.requestRedeem(USER, 100001100);
        assertTrue(escrow2.settle(USER), "aligned settle succeeds");
        assertEq(token2.balanceOf(USER), 100001100, "aligned amount paid in full");
        assertEq(token2.balanceOf(address(l12)), 0, "no dust on an aligned amount");
        assertEq(escrow2.claimOf(USER), 0, "aligned claim cleared");
    }
}
