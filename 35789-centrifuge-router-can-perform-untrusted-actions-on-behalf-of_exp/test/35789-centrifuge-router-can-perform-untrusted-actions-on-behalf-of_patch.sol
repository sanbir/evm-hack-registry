// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultRouter.requestDeposit()
// first requires `owner == msg.sender || owner == address(this)`, the check Centrifuge
// shipped in CentrifugeRouter after the Spearbit review (liquidity-pools commit 7b367a6).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/35789-centrifuge-router-can-perform-untrusted-actions-on-behalf-of.sol";

// Patch verification for finding 35789 (router acts for any owner who opened a vault).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35789-centrifuge-router-can-perform-untrusted-actions-on-behalf-of_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35789PatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address constant EXPLOIT = 0x15452EC016c4dc8c549E7fe6Ff4b26324Ea8b7A4;

    function _deployExploit() internal returns (Exploit e) {
        vm.setNonce(ATTACKER, 1);
        vm.prank(ATTACKER);
        e = new Exploit();
        assertEq(address(e), EXPLOIT, "exploit address as in the PoC");
    }

    /// Same Exploit, same run(): the router now refuses a request whose owner is not
    /// the caller, so run() reverts and nothing is taken.
    function test_patched_exploitBlocked() public {
        Exploit e = _deployExploit();

        vm.expectRevert(bytes("CentrifugeRouter/invalid-owner"));
        e.run();

        assertEq(e.moved(), 0, "nothing recorded as moved");
        assertEq(e.controller(), address(0), "no controller recorded");
        assertEq(e.asset().balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.vault().escrowed(), 0, "nothing escrowed");

        // The same steps one by one, so the owner's funds can be observed after the
        // rejected call: the owner opened the vault and still holds 1,000 USDC.
        Asset asset = e.asset();
        Vault vault = e.vault();
        VaultRouter router = e.router();
        Owner owner = e.owner();
        asset.mintAndApprove(address(owner), address(vault), Terms.AMOUNT);
        owner.openVault(address(vault));
        assertTrue(vault.isOperator(address(owner), address(router)), "vault is open");

        vm.prank(address(e));
        vm.expectRevert(bytes("CentrifugeRouter/invalid-owner"));
        router.requestDeposit(address(vault), Terms.AMOUNT, address(e), address(owner), 0);

        assertEq(asset.balanceOf(address(owner)), Terms.AMOUNT, "owner keeps 1,000 USDC");
        assertEq(asset.balanceOf(address(vault)), 0, "vault received nothing");
        assertEq(vault.claimable(address(e)), 0, "attacker controls no request");
    }

    /// An owner who opened the vault can still request a deposit for themselves through
    /// the router, and claim it back.
    function test_patched_ownerCanStillRequestDeposit() public {
        Asset asset = new Asset();
        Vault vault = new Vault(asset);
        VaultRouter router = new VaultRouter(asset);
        vault.setRouter(address(router));
        address alice = makeAddr("alice");
        asset.mintAndApprove(alice, address(vault), Terms.AMOUNT);

        vm.prank(alice);
        router.open(address(vault));
        vm.prank(alice);
        router.requestDeposit(address(vault), Terms.AMOUNT, alice, alice, 0);

        assertEq(asset.balanceOf(alice), 0, "alice's assets in the vault");
        assertEq(vault.claimable(alice), Terms.AMOUNT, "alice controls the request");
        assertEq(vault.lastOwner(), alice, "owner");

        vm.prank(alice);
        vault.claim(alice);
        assertEq(asset.balanceOf(alice), Terms.AMOUNT, "alice claimed 1,000 USDC");
    }

    /// The router can still fund a request from assets it holds (owner == router).
    function test_patched_routerOwnedDepositStillWorks() public {
        Asset asset = new Asset();
        Vault vault = new Vault(asset);
        VaultRouter router = new VaultRouter(asset);
        vault.setRouter(address(router));
        address bob = makeAddr("bob");
        asset.mintAndApprove(address(router), address(0), Terms.AMOUNT);

        vm.prank(bob);
        router.requestDeposit(address(vault), Terms.AMOUNT, bob, address(router), 0);

        assertEq(asset.balanceOf(address(router)), 0, "router balance deposited");
        assertEq(asset.balanceOf(address(vault)), Terms.AMOUNT, "vault holds it");
        assertEq(vault.claimable(bob), Terms.AMOUNT, "bob controls the request");
    }
}
