// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeManager.calculateFee
// accrues the protocol fee only when the reported asset is the vault's base asset,
// as Mellow shipped in flexible-vaults PR #6. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62109-h-4-protocol-fee-multiple-accrual-in-oraclesubmitreports-she.sol";

// Patch verification for finding 62109 (protocol fee multi-accrual in submitReports).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62109-h-4-protocol-fee-multiple-accrual-in-oraclesubmitreports-she_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62109PatchTest is Test {
    address constant ASSET0 = address(0xA0); // base
    address constant ASSET1 = address(0xA1);
    address constant ASSET2 = address(0xA2);
    address constant FEE_RECIPIENT = address(0xFEE);
    address constant LP = address(0x100);

    /// Same attack, patched FeeManager: non-base reports mint no protocol fee, so the
    /// exploit's own `require(feeShares > 300 ether)` reverts and the run is rolled back.
    function test_patched_exploitBlocked() public {
        vm.warp(1_700_000_000);
        Exploit e = new Exploit();

        vm.expectRevert(bytes("Fee recipient shares mismatch"));
        e.run();

        // run() rolled back: no LP mint, no fee shares.
        assertEq(e.shareManager().sharesOf(FEE_RECIPIENT), 0, "fee recipient got nothing");
        assertEq(e.shareManager().totalShares(), 0, "no shares minted");
        assertEq(e.shareManager().sharesOf(LP), 0, "LP mint rolled back");

        // Same three-report batch the exploit submits, without its >300e18 assertions:
        // the fee recipient receives the single-year 100e18, not the compounded >300e18.
        (FeeManager feeManager, ShareManager shareManager, Oracle oracle) = _vault();
        _seedYear(feeManager, shareManager, address(_vaultOf(oracle)));
        _submitThree(oracle);
        assertEq(shareManager.sharesOf(FEE_RECIPIENT), 100 ether, "single accrual");
        assertEq(shareManager.totalShares(), 1100 ether, "LP 1000 + fee 100");
        assertEq(shareManager.sharesOf(LP), 1000 ether, "LP shares unchanged");
    }

    /// Honest flow: a base-asset report still accrues one year of protocol fee, and a
    /// later non-base report in the same window does not charge that year again.
    function test_patched_baseReportStillAccruesOnce() public {
        vm.warp(1_700_000_000);
        (FeeManager feeManager, ShareManager shareManager, Oracle oracle) = _vault();
        address vault = address(_vaultOf(oracle));
        _seedYear(feeManager, shareManager, vault);

        Oracle.Report[] memory baseOnly = new Oracle.Report[](1);
        baseOnly[0] = Oracle.Report({asset: ASSET0, priceD18: 1e18});
        oracle.submitReports(baseOnly);
        assertEq(shareManager.sharesOf(FEE_RECIPIENT), 100 ether, "base report accrues 100e18");
        assertEq(feeManager.timestamps(vault), block.timestamp, "timestamp advanced");

        Oracle.Report[] memory nonBase = new Oracle.Report[](1);
        nonBase[0] = Oracle.Report({asset: ASSET1, priceD18: 1e18});
        oracle.submitReports(nonBase);
        assertEq(shareManager.sharesOf(FEE_RECIPIENT), 100 ether, "non-base report adds no fee");
        assertEq(shareManager.totalShares(), 1100 ether, "supply stays 1100e18");
    }

    function _vault()
        internal
        returns (FeeManager feeManager, ShareManager shareManager, Oracle oracle)
    {
        feeManager = new FeeManager();
        shareManager = new ShareManager();
        Vault vault = new Vault(feeManager, shareManager);
        oracle = new Oracle(vault);
        feeManager.setFeeRecipient(FEE_RECIPIENT);
        feeManager.setFees(1e5);
        feeManager.setBaseAsset(address(vault), ASSET0);
    }

    function _vaultOf(Oracle oracle) internal view returns (Vault) {
        return oracle.vault();
    }

    function _seedYear(FeeManager feeManager, ShareManager shareManager, address vault) internal {
        shareManager.mint(LP, 1000 ether);
        feeManager.setTimestamp(vault, block.timestamp - 365 days);
    }

    function _submitThree(Oracle oracle) internal {
        Oracle.Report[] memory reports = new Oracle.Report[](3);
        reports[0] = Oracle.Report({asset: ASSET2, priceD18: 1e18});
        reports[1] = Oracle.Report({asset: ASSET1, priceD18: 1e18});
        reports[2] = Oracle.Report({asset: ASSET0, priceD18: 1e18});
        oracle.submitReports(reports);
    }
}
