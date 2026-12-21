// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Dragma.WEAPON_SHARD_TABLE
// is the 56-bit constant 0xD2D282321E140A, so rarity 6 reads Mythic byte 0xD2.
// Everything else is byte-for-byte the vulnerable file, including DragmaFixed, the
// Exploit and the run it performs.
import "../patch/src/test/61819-h-02-hero-owner-with-mythical-weapon-can-never-receive-weapo.sol";

// Patch verification for finding 61819 (Mythical weapons mint 0 shards).
// The control (the Mythical claim pays 0 on the original code) is the PoC's own test,
// test/61819-h-02-hero-owner-with-mythical-weapon-can-never-receive-weapo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61819PatchTest is Test {
    /// Same run, patched Dragma: the Mythical claim mints 2 shards, so the exploit's
    /// check that the claim returned 0 fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Shard items = e.items();
        Dragma dragma = e.dragma();

        vm.expectRevert(bytes("mythical claim was not zero"));
        e.run();

        // The run was rolled back: the hero still holds 0 from that call.
        assertEq(e.claimed(), 0, "run state rolled back");
        assertEq(items.balanceOf(address(this)), 0, "rolled-back claim minted nothing");
        assertEq(items.balanceOf(e.LEGENDARY_HERO()), 0, "legendary path never reached");

        // The same Mythical claim the exploit makes now pays the 2 shards that were owed.
        dragma.setHero(1, address(this), 6, 3);
        (, uint256 minted) = dragma.claimBonus(1, 0, 0);
        assertEq(minted, 2, "mythical claim pays N");
        assertEq(items.balanceOf(address(this)), 2, "mythical hero received N");
        console2.log("patched mythical mint");
        console2.log(minted);
    }

    /// Honest claims still work: Mythical pays 2 at zone 3, Legendary still pays 2,
    /// and rarities 0-5 keep the bytes of the original 48-bit table.
    function test_patched_mythicalAndLowerRaritiesStillPay() public {
        Shard items = new Shard();
        Dragma dragma = new Dragma(items);

        assertEq(dragma.WEAPON_SHARD_TABLE(), 0xD2D282321E140A, "56-bit table");

        dragma.setHero(1, address(this), 6, 3);
        (, uint256 mythicMint) = dragma.claimBonus(1, 0, 0);
        assertEq(mythicMint, 2, "mythical zone 3 pays 2");
        assertEq(items.balanceOf(address(this)), 2, "mythical holder");

        address legendary = address(0xBEEF);
        dragma.setHero(2, legendary, 5, 3);
        (, uint256 legendMint) = dragma.claimBonus(2, 0, 0);
        assertEq(legendMint, 2, "legendary zone 3 still pays 2");
        assertEq(items.balanceOf(legendary), 2, "legendary holder");

        // Original table bytes for rarities 0-5, little-endian.
        uint256[6] memory orig = [uint256(0x0A), 0x14, 0x1E, 0x32, 0x82, 0xD2];
        for (uint256 r = 0; r < 6; r++) {
            uint256 b = (dragma.WEAPON_SHARD_TABLE() >> (r * 8)) & 0xff;
            assertEq(b, orig[r], "rarity byte unchanged");
        }
        uint256 mythicByte = (dragma.WEAPON_SHARD_TABLE() >> (6 * 8)) & 0xff;
        assertEq(mythicByte, 0xD2, "mythic byte");
    }
}
