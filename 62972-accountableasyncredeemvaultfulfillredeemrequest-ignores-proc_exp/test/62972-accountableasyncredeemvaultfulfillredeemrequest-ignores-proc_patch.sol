// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// AccountableAsyncRedeemVault.fulfillRedeemRequest follows processingMode and, under
// RequestPrice, settles at the price stored with the request (Cyfrin's recommended
// mitigation). Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import {
    Exploit,
    AccountableAsyncRedeemVault,
    AccountableAsyncRedeemVaultBase,
    MiniToken
} from "../patch/src/test/62972-accountableasyncredeemvaultfulfillredeemrequest-ignores-proc.sol";

// Patch verification for finding 62972 (fulfillRedeemRequest ignores processingMode).
// The control (the redeemer is shorted on the original code) is the PoC's own test,
// test/62972-accountableasyncredeemvaultfulfillredeemrequest-ignores-proc_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62972PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched vault: the RequestPrice redeem is settled at the locked 1e18,
    /// the redeemer gets the full 100 assets, so the run's check that it received the
    /// short 50 fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("expected 50 assets under buggy fulfilment"));
        e.run();

        // Rolled back: no shortfall recorded, nothing marked to the sink.
        assertEq(e.receivedAssets(), 0, "no short payout recorded");
        assertEq(e.shortfall(), 0, "no shortfall recorded");
        assertEq(e.vaultAddr(), address(0), "run rolled back");

        // The exact sequence the exploit performs, against the patched vault, step by step.
        MiniToken asset = new MiniToken("Vault Asset", "AST");
        AccountableAsyncRedeemVault vault = new AccountableAsyncRedeemVault(address(asset), address(this));
        asset.mint(address(vault), 100e18);
        vault.setProcessingMode(AccountableAsyncRedeemVaultBase.ProcessingMode.RequestPrice);
        vault.setSharePrice(1e18);
        vault.requestRedeem(100e18);
        vault.setSharePrice(5e17); // price falls before fulfilment
        vault.fulfillRedeemRequest(address(this), 100e18);
        uint256 got = vault.claim();

        assertEq(got, 100e18, "redeemer paid the locked-price 100 assets");
        assertEq(asset.balanceOf(address(this)), 100e18, "redeemer holds 100 assets");
        assertEq(asset.balanceOf(address(vault)), 0, "nothing retained by the vault");
        assertEq(vault.pendingShares(address(this)), 0, "request fully reduced");
        console2.log("patched payout (assets)", got);
    }

    /// CurrentPrice vaults are unchanged: fulfilment still uses the live share price.
    function test_patched_currentPriceModeUsesLivePrice() public {
        MiniToken asset = new MiniToken("Vault Asset", "AST");
        AccountableAsyncRedeemVault vault = new AccountableAsyncRedeemVault(address(asset), address(this));
        asset.mint(address(vault), 100e18);
        // processingMode defaults to CurrentPrice
        vault.setSharePrice(1e18);
        vault.requestRedeem(100e18);
        vault.setSharePrice(5e17);
        vault.fulfillRedeemRequest(address(this), 100e18);
        assertEq(vault.claim(), 50e18, "CurrentPrice settles at the live 0.5e18");
        assertEq(asset.balanceOf(address(vault)), 50e18, "rest stays in the vault");
    }

    /// RequestPrice honours the stored price in both directions and across partial
    /// fulfilments; only the operator can fulfil.
    function test_patched_requestPriceHonouredOnPartialFulfilments() public {
        MiniToken asset = new MiniToken("Vault Asset", "AST");
        AccountableAsyncRedeemVault vault = new AccountableAsyncRedeemVault(address(asset), address(this));
        asset.mint(address(vault), 200e18);
        vault.setProcessingMode(AccountableAsyncRedeemVaultBase.ProcessingMode.RequestPrice);
        vault.setSharePrice(1e18);
        vault.requestRedeem(100e18);
        assertEq(vault.requestSharePrice(address(this)), 1e18, "locked at 1e18");

        // Price rises: the redeemer still gets the locked price, not the higher one.
        vault.setSharePrice(15e17);
        vault.fulfillRedeemRequest(address(this), 40e18);
        assertEq(vault.pendingShares(address(this)), 60e18, "40 of 100 shares fulfilled");

        // Price falls: the remainder is also settled at the locked price.
        vault.setSharePrice(5e17);
        vault.fulfillRedeemRequest(address(this), 60e18);
        assertEq(vault.claim(), 100e18, "40 + 60 shares at 1e18");
        assertEq(vault.pendingShares(address(this)), 0, "fully fulfilled");

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("not operator/strategy"));
        vault.fulfillRedeemRequest(address(this), 1);
    }
}
