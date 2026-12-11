// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contract (patch/fix.diff): before the vault drops a token's
// stake from its accounting (the model of stNXM.removeTokenIdAtIndex), it requires that the
// token has no stake left, as EaseDeFi did in stNXM-Contracts commit beea701. Everything
// else is byte-for-byte the vulnerable file, including the run it performs.
import "../patch/src/test/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and.sol";

// Patch verification for finding 64083 (stNXM: the owner hides a staked NFT with
// removeTokenIdAtIndex, mints shares while totalAssets is understated, then re-exposes it).
// The control (the share inflation happens on the original code) is the PoC's own test,
// test/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding64083PatchTest is Test {
    /// Same run, patched contract: the token still carries 100 of stake, so removing it from
    /// the accounting reverts. totalAssets never drops to 100, no shares are minted at the
    /// deflated price, and the vault state is exactly what it was.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.assets(), 200, "setup: 200 of assets, 100 of them staked in the NFT");
        assertEq(e.totalShares(), 100, "setup: 100 shares outstanding");

        vm.expectRevert(bytes("Token still has a stake."));
        e.run();

        assertEq(e.assets(), 200, "the staked NFT is still counted in the assets");
        assertEq(e.totalShares(), 100, "shares unchanged");
        assertEq(e.attackerShares(), 0, "no shares minted at the deflated price");
        assertFalse(e.harmed(), "no share inflation");
        console2.log("patched: assets after the blocked removal", e.assets());
        console2.log("patched: attacker shares", e.attackerShares());
    }

    /// The patched contract keeps working: a blocked removal leaves the vault's accounting
    /// intact and does not brick it (the same call fails the same way again, the views
    /// still answer), and a deposit of 100 priced on the intact 200 of assets would mint the
    /// fair 50 shares, which is not the >50 the attack needs.
    function test_patched_accountingStaysIntact() public {
        Exploit e = new Exploit();
        for (uint256 i = 0; i < 2; i++) {
            vm.expectRevert(bytes("Token still has a stake."));
            e.run();
        }
        assertEq(e.assets(), 200, "assets still include the staked NFT");
        assertEq(e.totalShares(), 100, "shares unchanged");
        assertEq(e.attackerShares(), 0, "nothing minted");
        assertFalse(e.harmed(), "not harmed");

        uint256 fairShares = 100 * e.totalShares() / e.assets();
        assertEq(fairShares, 50, "a 100 deposit at the true 200 of assets mints 50 shares");
        console2.log("fair shares for a 100 deposit", fairShares);
    }
}
