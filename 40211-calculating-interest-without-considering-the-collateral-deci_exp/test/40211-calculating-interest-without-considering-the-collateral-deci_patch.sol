// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.outstandingInterestOf
// scales the TCAP-to-collateral quote by 10 ** assetDecimals / 10 ** 18, the formula
// Cryptex shipped in tcapv2.0 PR 9. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/40211-calculating-interest-without-considering-the-collateral-deci.sol";

// Patch verification for finding 40211 (Cryptex Vault.outstandingInterestOf ignores the
// collateral decimals). The control (the 100 USDC withdrawal underflows on the original
// code) is the PoC's own test,
// test/40211-calculating-interest-without-considering-the-collateral-deci_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40211PatchTest is Test {
    /// Same run, patched vault: the quote is 0.1e6, so the exploit's check that it got the
    /// unscaled 0.1e18 fails. The deposit is not locked: the borrower withdraws 99.9 USDC.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vault vault = e.vault();
        Collateral usdc = e.collateral();

        vm.expectRevert(bytes("quotes 0.1e18"));
        e.run();

        // The run was rolled back; the pocket is still 100 USDC with 0.1 TCAP of interest.
        assertEq(usdc.balanceOf(address(vault)), 100e6, "vault holds the deposit");
        assertEq(vault.outstandingInterestOf(address(e), 1), 0.1e6, "interest quoted as 0.1 USDC");
        assertEq(vault.collateralOf(address(e), 1), 99.9e6, "collateralOf no longer underflows");

        // The same pocket's withdrawal now goes through: the borrower is paid 99.9 USDC,
        // the vault keeps 0.1 USDC of interest.
        uint256 paid = vault.withdraw(address(e), 1);
        assertEq(paid, 99.9e6, "withdraw pays 99.9 USDC");
        assertEq(usdc.balanceOf(address(e)), 99.9e6, "borrower received the collateral");
        assertEq(usdc.balanceOf(address(vault)), 0.1e6, "vault keeps the 0.1 USDC interest");
        console2.log("patched quote (collateral units)", vault.outstandingInterestOf(address(e), 1));
        console2.log("paid to borrower", paid);
    }

    /// The patched conversion is right across amounts: zero interest charges nothing,
    /// 1 TCAP charges 1 USDC, and the payout is deposit minus the scaled interest.
    function test_patched_interestScaledToCollateralDecimals() public {
        Collateral usdc = new Collateral();
        Vault vault = new Vault(usdc);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        usdc.mint(address(vault), 600e6);

        vault.fundPocket(alice, 1, 100e6, 0);
        assertEq(vault.outstandingInterestOf(alice, 1), 0, "no interest, no charge");
        assertEq(vault.collateralOf(alice, 1), 100e6, "full collateral");
        assertEq(vault.withdraw(alice, 1), 100e6, "alice paid in full");
        assertEq(usdc.balanceOf(alice), 100e6, "alice balance");
        assertEq(vault.collateralOf(alice, 1), 0, "pocket emptied");

        vault.fundPocket(bob, 7, 500e6, 1 ether);
        assertEq(vault.outstandingInterestOf(bob, 7), 1e6, "1 TCAP is 1 USDC at 1:1 prices");
        assertEq(vault.withdraw(bob, 7), 499e6, "bob paid deposit minus 1 USDC");
        assertEq(usdc.balanceOf(bob), 499e6, "bob balance");
        assertEq(usdc.balanceOf(address(vault)), 1e6, "vault keeps the interest");
    }
}
