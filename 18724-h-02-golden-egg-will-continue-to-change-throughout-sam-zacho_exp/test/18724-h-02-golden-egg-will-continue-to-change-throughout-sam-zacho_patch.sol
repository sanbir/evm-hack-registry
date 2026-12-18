// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SoundEdition snapshots the
// total minted on the first samMint and editionMaxMintable() uses that snapshot from then
// on, the fix Sound shipped (SoundEditionV1_2). Everything else is byte-for-byte the
// vulnerable file, including OpenGoldenEggMetadata, the Exploit and the run it performs.
import "../patch/src/test/18724-h-02-golden-egg-will-continue-to-change-throughout-sam-zacho.sol";

// Patch verification for finding 18724 (golden egg id moves with every SAM mint).
// The control (the egg moves from 4 to 3 on the original code) is the PoC's own test,
// test/18724-h-02-golden-egg-will-continue-to-change-throughout-sam-zacho_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18724PatchTest is Test {
    address internal constant SELLER = 0x2222222222222222222222222222222222222222;
    address internal constant MINTER = 0x4444444444444444444444444444444444444444;

    /// Same run, patched edition: the SAM mint no longer moves the egg, so the run's
    /// check that the egg moved to 3 fails and the whole purchase is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SoundEdition edition = e.edition();
        OpenGoldenEggMetadata meta = e.meta();
        PaymentToken token = e.token();

        vm.expectRevert(bytes("egg did not move to 3"));
        e.run();

        // The run was rolled back: the seller holds no payment, nothing was seeded.
        assertEq(token.balanceOf(SELLER), 0, "seller not paid");
        assertEq(token.balanceOf(address(e)), 0, "buyer holds nothing");
        assertEq(edition.ownerOf(4), address(0), "no token 4 yet");

        // The same steps without the exploit's bug assertions: buy the egg, then a SAM mint.
        edition.seedSale(7, 4, SELLER);
        uint256 eggBefore = meta.getGoldenEggTokenId(address(edition));
        assertEq(eggBefore, 4, "egg before the SAM mint");
        edition.give(eggBefore, address(this));

        uint256 newId = edition.samMint(MINTER);
        assertEq(newId, 5, "SAM minted token 5");
        assertEq(edition.ownerOf(5), MINTER, "minter owns 5");
        assertEq(edition.editionMaxMintable(), 4, "max frozen at 4");

        uint256 eggAfter = meta.getGoldenEggTokenId(address(edition));
        assertEq(eggAfter, 4, "egg still 4 after the SAM mint");
        assertEq(edition.ownerOf(eggAfter), address(this), "buyer still holds the egg");

        console2.log("patched egg before", eggBefore);
        console2.log("patched egg after", eggAfter);
    }

    /// The patched edition still mints and reports correctly: the egg follows the fixed-price
    /// sale size until the first SAM mint, then stays put however many SAM mints follow.
    function test_patched_samMintsKeepEggFixed() public {
        OpenGoldenEggMetadata meta = new OpenGoldenEggMetadata();

        // A sale of 6: before any SAM mint the max is the live total, egg = (7 % 6) + 1 = 2.
        SoundEdition ed = new SoundEdition();
        ed.seedSale(7, 6, SELLER);
        assertEq(ed.editionMaxMintable(), 6, "live total before SAM");
        assertEq(meta.getGoldenEggTokenId(address(ed)), 2, "egg of a 6-token sale");

        // Three SAM mints: ids 7, 8, 9 go to the minter; max and egg stay frozen.
        for (uint256 i = 0; i < 3; ++i) {
            uint256 id = ed.samMint(MINTER);
            assertEq(id, 7 + i, "sequential ids");
            assertEq(ed.ownerOf(id), MINTER, "minter owns the new id");
            assertEq(ed.editionMaxMintable(), 6, "max frozen at the sale size");
            assertEq(meta.getGoldenEggTokenId(address(ed)), 2, "egg frozen");
        }
        assertEq(ed.ownerOf(2), SELLER, "egg holder unchanged");

        // Nothing minted before the SAM: the snapshot is 0, the lower clamp keeps the modulus at 1.
        SoundEdition empty = new SoundEdition();
        empty.seedSale(7, 0, SELLER);
        empty.samMint(MINTER);
        empty.samMint(MINTER);
        assertEq(empty.editionMaxMintable(), 1, "clamped to the lower bound");
        assertEq(meta.getGoldenEggTokenId(address(empty)), 1, "egg is token 1");

        // Unrevealed randomness still means no egg.
        SoundEdition unrevealed = new SoundEdition();
        unrevealed.seedSale(0, 4, SELLER);
        unrevealed.samMint(MINTER);
        assertEq(meta.getGoldenEggTokenId(address(unrevealed)), 0, "no egg before reveal");

        // The control contract in the file (EditionFixed) still freezes at 4 on top of the patch.
        Exploit e = new Exploit();
        e.runControl();
        assertEq(e.controlEgg(), 4, "control egg 4");
    }
}
