// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CollateralManager measures
// revenue, and every revenue baseline, as the value of the vault shares it owns
// (previewRedeem(balanceOf(this))) instead of the vault's raw totalAssets(). Tenbin's
// shipped CollateralManager does the same via _totalAssets() =
// convertToAssets(balanceOf(this)). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import {
    Exploit,
    CollateralManager,
    MiniToken,
    MiniVault,
    IERC4626
} from "../patch/src/test/64975-direct-vault-deposits-incorrectly-counted-as-revenue-leading.sol";

// Patch verification for finding 64975 (direct vault deposits counted as revenue).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64975-direct-vault-deposits-incorrectly-counted-as-revenue-leading_exp.sol.
//
// Run: forge test --offline -vv
contract DirectVaultDepositAsRevenuePatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant THIRD_PARTY = 0x000000000000000000000000000000000000bEEF;

    uint256 internal constant VAULT_PRINCIPAL = 1000 ether;
    uint256 internal constant MANAGER_RESERVE = 1000 ether;
    uint256 internal constant D = 1000 ether; // third-party direct deposit

    /// Same attack, patched manager: the third-party deposit adds no value to the
    /// manager's own shares, so revenue is 0 and the collector's 1000 withdrawal reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken collateral = MiniToken(e.collateralAddr());
        MiniVault vault = MiniVault(e.vaultAddr());
        CollateralManager manager = CollateralManager(e.managerAddr());
        assertEq(collateral.balanceOf(address(manager)), MANAGER_RESERVE, "setup: manager reserve");

        vm.expectRevert(CollateralManager.ExceedsPendingRevenue.selector);
        e.run();

        // The manager's principal is untouched and nothing reached the sink.
        assertEq(collateral.balanceOf(address(manager)), MANAGER_RESERVE, "manager reserve intact");
        assertEq(collateral.balanceOf(SINK), 0, "sink got nothing");
        assertEq(collateral.balanceOf(address(e)), 0, "collector got nothing");
        assertEq(manager.pendingRevenue(address(collateral)), 0, "no revenue booked");
        assertEq(vault.balanceOf(address(manager)), VAULT_PRINCIPAL, "manager still owns its vault shares");
    }

    /// The same third-party deposit made outside run(): the patched accounting books
    /// no revenue, so any collector withdrawal is rejected while the third party keeps
    /// its own shares.
    function test_patched_thirdPartyDepositIsNotRevenue() public {
        (MiniToken collateral, MiniVault vault, CollateralManager manager) = _deployManager();

        collateral.mint(address(this), D);
        collateral.approve(address(vault), D);
        vault.deposit(D, THIRD_PARTY);
        assertEq(vault.totalAssets(), VAULT_PRINCIPAL + D, "vault totalAssets doubled");

        vm.expectRevert(CollateralManager.ExceedsPendingRevenue.selector);
        manager.withdrawRevenue(address(collateral), 1);

        assertEq(collateral.balanceOf(address(manager)), MANAGER_RESERVE, "principal untouched");
        assertEq(vault.balanceOf(THIRD_PARTY), D, "third party keeps its shares");
    }

    /// Real yield is still revenue: yield accrues to all shareholders pro rata, and the
    /// collector can withdraw exactly the manager's share of it, and no more.
    function test_patched_realYieldStillWithdrawable() public {
        (MiniToken collateral, MiniVault vault, CollateralManager manager) = _deployManager();

        // A third party owns half of the vault ...
        collateral.mint(address(this), D);
        collateral.approve(address(vault), D);
        vault.deposit(D, THIRD_PARTY);
        // ... and the vault earns 200 of yield (assets in, no new shares).
        collateral.mint(address(vault), 200 ether);

        // The manager's 1000 shares are now worth 1100: 100 of real revenue.
        assertEq(vault.previewRedeem(vault.balanceOf(address(manager))), 1100 ether, "manager share value");

        manager.withdrawRevenue(address(collateral), 100 ether);
        assertEq(collateral.balanceOf(address(this)), 100 ether, "collector received the real yield");
        assertEq(manager.pendingRevenue(address(collateral)), 0, "revenue fully withdrawn");
        assertEq(manager.lastTotalAssets(address(collateral)), 1100 ether, "baseline = owned share value");

        // Nothing more is withdrawable until the vault earns again.
        vm.expectRevert(CollateralManager.ExceedsPendingRevenue.selector);
        manager.withdrawRevenue(address(collateral), 1);
        assertEq(collateral.balanceOf(address(manager)), MANAGER_RESERVE - 100 ether, "only the yield left");
    }

    function _deployManager() internal returns (MiniToken collateral, MiniVault vault, CollateralManager manager) {
        collateral = new MiniToken("Tenbin Collateral", "LOST-COLL");
        vault = new MiniVault(collateral);
        manager = new CollateralManager();
        manager.setupGrantCollector(address(this));
        manager.setupRegisterVault(address(collateral), IERC4626(address(vault)));
        collateral.mint(address(manager), VAULT_PRINCIPAL + MANAGER_RESERVE);
        manager.setupDepositPrincipal(address(collateral), VAULT_PRINCIPAL);
        assertEq(manager.lastTotalAssets(address(collateral)), VAULT_PRINCIPAL, "baseline after deposit");
    }
}
