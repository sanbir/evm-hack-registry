// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault._claimDeposit() reverts
// with NoClaimAvailable when the owner's last request belongs to the current, unsettled
// epoch, the check Amphor shipped in AsyncVault._claimDeposit (commit 981c354). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/30916-h-1-claim-functions-dont-validate-if-the-epoch-is-settled-sh.sol";

// Patch verification for finding 30916 (Amphor H-1: claim functions don't validate if the
// epoch is settled). The control (the attack succeeds on the original code) is the PoC's own
// test, test/30916-h-1-claim-functions-dont-validate-if-the-epoch-is-settled-sh_exp.sol.
//
// Run offline: forge test --offline -vv
contract AmphorEpochClaimPatchTest is Test {
    uint256 constant AMOUNT = 500e18;

    /// Same attack, patched vault: the attacker's claimAndRequestDeposit(0, alice, "")
    /// reverts, so Alice's pending request survives and her assets stay accounted for.
    function test_patched_exploitBlocked() public {
        // 1. The PoC's own Exploit, unchanged: run() now reverts on the attacker's call.
        Exploit exploit = new Exploit();
        Vault vault = exploit.vault();
        MockAsset asset = exploit.asset();
        address alice = address(exploit.alice());

        vm.expectRevert(abi.encodeWithSelector(Vault.NoClaimAvailable.selector, alice));
        exploit.run();
        // The whole run is rolled back: Alice still holds her 500 assets, nothing is trapped.
        assertEq(asset.balanceOf(alice), AMOUNT, "alice keeps her assets");
        assertEq(asset.balanceOf(address(vault)), 0, "nothing trapped in the vault");

        // 2. The same steps one by one: Alice's request survives the attacker's call.
        vault = new Vault(address(asset));
        UserProxy victim = new UserProxy();
        GriefAttacker attacker = new GriefAttacker();
        asset.mint(address(victim), AMOUNT);

        vault.close();
        victim.approveAndRequestDeposit(vault, asset, AMOUNT);
        assertEq(vault.pendingDepositRequest(address(victim)), AMOUNT, "request created");

        vm.expectRevert(abi.encodeWithSelector(Vault.NoClaimAvailable.selector, address(victim)));
        attacker.wipeVictimRequest(vault, address(victim));

        assertEq(vault.pendingDepositRequest(address(victim)), AMOUNT, "request NOT wiped");
        assertEq(asset.balanceOf(address(vault)), AMOUNT, "assets still backed by the request");

        // ...and once the epoch settles, Alice gets her shares (1:1 snapshot).
        vault.settleAndOpen(499, 499);
        assertEq(victim.claimDeposit(vault), AMOUNT, "alice claims 500 shares");
        assertEq(vault.balanceOf(address(victim)), AMOUNT, "shares credited");
    }

    /// A user claiming their own request in the same epoch (the finding's scenario A) is
    /// refused instead of silently converting 500 assets into 0 shares.
    function test_patched_selfClaimSameEpochReverts() public {
        MockAsset asset = new MockAsset();
        Vault vault = new Vault(address(asset));
        UserProxy alice = new UserProxy();
        asset.mint(address(alice), AMOUNT);

        vault.close();
        alice.approveAndRequestDeposit(vault, asset, AMOUNT);

        vm.expectRevert(abi.encodeWithSelector(Vault.NoClaimAvailable.selector, address(alice)));
        alice.claimDeposit(vault);
        assertEq(vault.pendingDepositRequest(address(alice)), AMOUNT, "request kept");
        assertEq(vault.balanceOf(address(alice)), 0, "no shares yet");
    }

    /// Honest flows still work: claim after settlement mints the right shares, and
    /// claimAndRequestDeposit claims a settled request and queues a new one.
    function test_patched_claimAfterSettleStillWorks() public {
        MockAsset asset = new MockAsset();
        Vault vault = new Vault(address(asset));
        UserProxy alice = new UserProxy();
        asset.mint(address(alice), AMOUNT);
        asset.mint(address(this), 100e18);

        vault.close();
        alice.approveAndRequestDeposit(vault, asset, AMOUNT);

        // Settle epoch 1 at 1:1 (snapshot + 1 == 500 inside _convertToShares) and reopen.
        vault.settleAndOpen(499, 499);
        assertEq(vault.previewClaimDeposit(address(alice)), AMOUNT, "500 shares claimable");

        uint256 shares = alice.claimDeposit(vault);
        assertEq(shares, AMOUNT, "alice receives 500 shares");
        assertEq(vault.balanceOf(address(alice)), AMOUNT, "shares credited");
        assertEq(vault.totalSupply(), AMOUNT, "supply minted");

        // A first-time requester (no previous request) can still use claimAndRequestDeposit.
        vault.close();
        asset.approve(address(vault), 100e18);
        vault.claimAndRequestDeposit(100e18, address(this), "");
        assertEq(vault.pendingDepositRequest(address(this)), 100e18, "new request queued");
        assertEq(asset.balanceOf(address(vault)), AMOUNT + 100e18, "assets pulled in");
    }
}
