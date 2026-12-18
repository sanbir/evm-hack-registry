// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultCore.mintMultiple() and
// VaultCore.mint() carry Origin's nonReentrant guard (TOB-OUSD-10, origin-dollar commit
// c9e3adc). Everything else is byte-for-byte the vulnerable file, including CallbackAsset,
// the Exploit and the attack it runs.
import "../patch/src/test/18201-reentrancy-and-untrusted-contract-call-in-mintmultiple-diffi.sol";

/// An honest ERC20-like asset: transferFrom does not call back into the vault.
contract PlainAsset {
    uint256 public pulled;

    function transferFrom(address, address, uint256 amount) external returns (bool) {
        pulled += amount;
        return true;
    }
}

// Patch verification for finding 18201 (reentrancy and untrusted contract call in mintMultiple).
// The control (the callback re-enters on the original code) is the PoC's own test,
// test/18201-reentrancy-and-untrusted-contract-call-in-mintmultiple-diffi_exp.sol.
//
// Run: forge test --offline -vv
contract MintMultipleReentrancyPatchTest is Test {
    /// Same attack, patched vault: the callback's mint() hits the held lock and reverts,
    /// which unwinds the transfer and mintMultiple, so run() reverts as a whole.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("Reentrant call"));
        exploit.run();
    }

    /// The same steps outside run(), so the vault's state can be read after the failed call:
    /// no re-entry is recorded and no temporary imbalance is left behind.
    function test_patched_callbackCannotReenter() public {
        VaultCore vault = new VaultCore();
        CallbackAsset asset = new CallbackAsset(vault);
        address[] memory assets = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        assets[0] = address(asset);
        amounts[0] = 1;

        vm.expectRevert(bytes("Reentrant call"));
        vault.mintMultiple(assets, amounts);

        assertEq(vault.rebaseCount(), 0, "no re-entrant mint");
        assertEq(vault.temporaryImbalance(), 0, "no imbalance left");
        assertFalse(asset.calledBack(), "callback state rolled back");
    }

    /// The vault still works: mintMultiple with honest assets settles, and the lock is
    /// released afterwards so a later mint() succeeds.
    function test_patched_mintMultipleAndMintStillWork() public {
        VaultCore vault = new VaultCore();
        PlainAsset a = new PlainAsset();
        PlainAsset b = new PlainAsset();
        address[] memory assets = new address[](2);
        uint256[] memory amounts = new uint256[](2);
        assets[0] = address(a);
        assets[1] = address(b);
        amounts[0] = 100;
        amounts[1] = 250;

        vault.mintMultiple(assets, amounts);
        assertEq(a.pulled(), 100, "asset a pulled");
        assertEq(b.pulled(), 250, "asset b pulled");
        assertEq(vault.temporaryImbalance(), 0, "imbalance settled");

        vault.mint(7);
        assertEq(vault.rebaseCount(), 1, "mint after mintMultiple");
        assertEq(vault.temporaryImbalance(), 7, "mint recorded");

        vault.mint(3);
        assertEq(vault.rebaseCount(), 2, "second mint");
        assertEq(vault.temporaryImbalance(), 10, "second mint recorded");
    }
}
