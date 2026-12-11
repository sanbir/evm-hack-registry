// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeVault._accruedPerformanceFee
// prices one 18-decimal share (convertToAssets(10 ** 18)) and scales the fee by that same
// 1e18 share unit, as the Zokyo recommendation asks. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/45889-converttoassets-is-receiving-assets-decimals-instead-of-shar.sol";

// Patch verification for finding 45889 (Vaultcraft _accruedPerformanceFee passes
// 10 ** asset.decimals() to convertToAssets).
// The control (the fee is skipped on the original code) is the PoC's own test,
// test/45889-converttoassets-is-receiving-assets-decimals-instead-of-shar_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45889PatchTest is Test {
    /// Same run, patched vault: the performance fee is 100 USDC, so the exploit's check
    /// that the buggy fee was 0 fails and the whole run (fee skip + redeem) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeVault vault = e.vault();
        MockERC20 usdc = e.asset();
        address feeTo = address(e.feeTo());

        // The vulnerable branch (shareUnit == false) now prices one 18-decimal share.
        assertFalse(vault.shareUnit(), "attacked vault uses the formerly buggy branch");
        assertEq(vault._accruedPerformanceFee(), 100_000_000, "fee is 100 USDC, not 0");

        vm.expectRevert(bytes("buggy fee was not zero"));
        e.run();

        // Nothing moved: the vault still holds 2000 USDC, nobody redeemed the unpaid fee.
        assertEq(usdc.balanceOf(address(vault)), 2_000_000_000, "vault keeps 2000 USDC");
        assertEq(usdc.balanceOf(address(e)), 0, "depositor did not redeem the fee");
        assertEq(usdc.balanceOf(feeTo), 0, "rolled back");
        assertEq(vault.totalAssets(), 2_000_000_000, "accounting unchanged");
    }

    /// Honest flow on the patched vault: takeFee pays the fee recipient 100 USDC and the
    /// depositor redeems the remaining 1900 USDC, the same split the control vault gives.
    function test_patched_feeTakenThenRedeem() public {
        MockERC20 usdc = new MockERC20();
        address feeTo = address(0xFEE);
        address depositor = address(0xD0);
        FeeVault vault = new FeeVault(usdc, feeTo, false);
        FeeVault control = new FeeVault(usdc, address(0xC0), true);
        usdc.mint(address(vault), 2_000_000_000);
        usdc.mint(address(control), 2_000_000_000);

        // One whole share is worth 2 USDC, 1 USDC above the high-water mark.
        assertEq(vault.convertToAssets(1e18), 2_000_000, "one share = 2 USDC");
        assertEq(vault._accruedPerformanceFee(), control._accruedPerformanceFee(), "same fee as control");

        uint256 fee = vault.takeFee();
        assertEq(fee, 100_000_000, "10% of 1 USDC profit x 1000 shares");
        assertEq(usdc.balanceOf(feeTo), 100_000_000, "fee recipient paid");

        // After the fee, a share is worth 1.9 USDC; no fee is owed again until it rises.
        assertEq(vault.redeem(depositor), 1_900_000_000, "depositor gets the rest");
        assertEq(usdc.balanceOf(depositor), 1_900_000_000, "depositor balance");
        assertEq(vault._accruedPerformanceFee(), 0, "empty vault: share value 0, under the mark");
        console2.log("patched fee (USDC wei)", fee);
    }

    /// No over-charging: when one share is worth exactly the high-water mark (1 USDC),
    /// or less, the patched vault takes no fee.
    function test_patched_noFeeAtOrBelowHighWaterMark() public {
        MockERC20 usdc = new MockERC20();
        FeeVault vault = new FeeVault(usdc, address(0xFEE), false);
        usdc.mint(address(vault), 2_000_000_000);

        vm.store(address(vault), bytes32(uint256(1)), bytes32(uint256(1_000_000_000))); // totalAssets = 1000 USDC
        assertEq(vault.convertToAssets(1e18), 1_000_000, "one share = 1 USDC = high-water mark");
        assertEq(vault._accruedPerformanceFee(), 0, "no profit, no fee");
        assertEq(vault.takeFee(), 0, "takeFee pays nothing");
        assertEq(usdc.balanceOf(address(0xFEE)), 0, "fee recipient unpaid");

        vm.store(address(vault), bytes32(uint256(1)), bytes32(uint256(1_100_000_000))); // 1.1 USDC per share
        assertEq(vault._accruedPerformanceFee(), 10_000_000, "10% of 0.1 USDC x 1000 shares = 10 USDC");
    }
}
