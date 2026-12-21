// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Dragma._calculateBonusRewards
// loops i < 4 so the bronze byte in bits 24-31 is read, as Shieldify H-01 recommends.
// Everything else is byte-for-byte the vulnerable file, including DragmaFixed and the
// Exploit and the run it performs.
import "../patch/src/test/61818-h-01-hero-owner-can-never-receive-bronze-tier-gacha-tokens-s.sol";

// Patch verification for finding 61818 (bronze gacha is never minted).
// The control (the claim pays 0 on the original code) is the PoC's own test,
// test/61818-h-01-hero-owner-can-never-receive-bronze-tier-gacha-tokens-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61818PatchTest is Test {
    /// Same run, patched Dragma: claimBonus returns token id 1, so the exploit's
    /// check that the claim was 0 fails and the mint is rolled back with run().
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("bronze claim was not zero"));
        e.run();

        // The run was rolled back: the hero was not paid, and the stored hero is gone.
        assertEq(e.items().balanceOf(address(this)), 0, "hero unpaid after revert");
        (address owner,,) = e.dragma().heroes(1);
        assertEq(owner, address(0), "setHero rolled back");

        // The same Dragma the exploit deployed now pays the bronze the four-tier loop owes.
        e.dragma().setHero(1, address(this), 0, 6);
        uint256 id = e.dragma().claimBonus(1, 0, 0);
        assertEq(id, 1, "bronze id");
        assertEq(e.items().balanceOf(address(this)), 1, "hero paid N");
        emit log_named_uint("patched bronze paid", e.items().balanceOf(address(this)));
    }

    /// An honest claim with the PoC's inputs still works and pays the one bronze token
    /// the table owes at rarity 0, zone 6.
    function test_patched_claimPaysBronze() public {
        Bronze items = new Bronze();
        Dragma dragma = new Dragma(items);
        address hero = address(0xB0B);
        dragma.setHero(1, hero, 0, 6);

        uint256 id = dragma.claimBonus(1, 0, 0);
        assertEq(id, 1, "bronze id");
        assertEq(items.balanceOf(hero), 1, "honest claim paid N");

        (address owner, uint256 rarity, uint256 zone) = dragma.heroes(1);
        assertEq(owner, hero, "owner stored");
        assertEq(rarity, 0, "rarity stored");
        assertEq(zone, 6, "zone stored");
    }
}
