// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): HyperEvmVault._calculateFee
// charges the management fee on `grossAssets` and no longer subtracts
// `$.requestSum.assets`, the change Blueberry shipped in commit bc685d7.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/61468-c-01-incorrect-fee-due-to-double-subtracting-requestsumasset.sol";

// Patch verification for finding 61468 (C-01: _calculateFee double-subtracts
// requestSum.assets). The control (the fee is undercharged on the original code)
// is the PoC's own test,
// test/61468-c-01-incorrect-fee-due-to-double-subtracting-requestsumasset_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61468PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant TOTAL_TVL = 1000e18;
    uint256 internal constant PENDING = 400e18;
    uint256 internal constant FEE_BPS = 200;

    /// Same run, patched vault: previewFee returns the full 12e18, so the
    /// exploit's check that the fee was undercollected fails and nothing is
    /// marked to the sink.
    function test_patched_exploitBlocked() public {
        vm.warp(400 days);

        Exploit e = new Exploit();
        vm.expectRevert(bytes("fee not undercollected"));
        e.run();

        // The run was rolled back: no shortfall marked.
        assertEq(e.token().balanceOf(SINK), 0, "sink holds no shortfall");

        // Re-apply the same vault configuration the exploit builds and read the fee.
        HyperEvmVault vault = e.vault();
        vault.addEscrow(address(e.escrow()));
        vault.setRequestSumAssets(PENDING);
        vault.setManagementFeeBps(FEE_BPS);
        vault.setLastFeeCollectionTimestamp(block.timestamp - vault.ONE_YEAR());

        assertEq(vault.totalEscrowValue(), 600e18, "grossAssets still nets pending once");
        assertEq(vault.previewFee(), 12e18, "fee is 2% of the 600e18 netted TVL");
    }

    /// Honest fee reads still work: pending redemptions are excluded once, a
    /// vault with nothing pending is charged on full TVL, and a pending amount
    /// that would have underflowed the second subtraction still returns a fee.
    function test_patched_feeUsesNettedGrossAssets() public {
        vm.warp(400 days);

        MiniToken token = new MiniToken();
        HyperEvmVault vault = new HyperEvmVault(token);
        VaultEscrow escrow = new VaultEscrow(TOTAL_TVL);
        vault.addEscrow(address(escrow));
        vault.setManagementFeeBps(FEE_BPS);
        vault.setLastFeeCollectionTimestamp(block.timestamp - vault.ONE_YEAR());

        vault.setRequestSumAssets(0);
        assertEq(vault.totalEscrowValue(), TOTAL_TVL, "no pending: TVL unchanged");
        assertEq(vault.previewFee(), 20e18, "2% of 1000e18");

        vault.setRequestSumAssets(PENDING);
        assertEq(vault.totalEscrowValue(), 600e18, "pending subtracted once");
        assertEq(vault.previewFee(), 12e18, "2% of 600e18");

        // Vulnerable code: grossAssets = 1000e18 - 600e18 = 400e18, then
        // 400e18 - 600e18 underflows. The patched fee is 2% of 400e18.
        vault.setRequestSumAssets(600e18);
        assertEq(vault.totalEscrowValue(), 400e18, "larger pending still nets once");
        assertEq(vault.previewFee(), 8e18, "fee collection does not underflow");
    }
}
