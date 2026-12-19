// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: ArtEnded reverts when block.timestamp >= art.endTime, so the
// minimum endTime updateArtSettings accepts (now) does not mint. The Exploit
// and its calldata are unchanged.
import "../patch/src/test/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at.sol";

// Patch verification for Code4rena 2024-08-phi H-04 (#41090).
// The control (the attack succeeds on the original code) is
// test/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract PhiForcedEndTimeExtensionPatchTest is Test {
    /// Same attack, patched claim gate: the backrun reverts ArtEnded and the
    /// residual supply stays unminted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.factory().numberMintedOf(e.ART_ID()), e.ALREADY_MINTED(), "setup: 500 already minted");
        assertEq(e.artToken().balanceOf(e.ATTACKER(), e.ART_ID()), 0, "setup: attacker holds nothing");
        assertEq(e.factory().endTimeOf(e.ART_ID()), 0, "setup: window already closed");

        vm.expectRevert(PhiFactory.ArtEnded.selector);
        e.run();

        assertEq(e.artToken().balanceOf(e.ATTACKER(), e.ART_ID()), 0, "attacker still holds nothing");
        assertEq(e.factory().numberMintedOf(e.ART_ID()), e.ALREADY_MINTED(), "residual 500 not minted");
        assertEq(e.factory().endTimeOf(e.ART_ID()), 0, "reverted update did not keep endTime");
    }

    /// A settings refresh at endTime == now does not mint. An intentional future
    /// endTime still mints before that timestamp, and the end timestamp itself is closed.
    function test_patched_refreshAtNowStaysClosedAndFutureWindowMints() public {
        MockArt art = new MockArt();
        PhiFactory factory = new PhiFactory(art);
        uint256 artId = factory.seedEndedArt(address(this), address(this), 1000, 500, 0, "ipfs://old");

        vm.expectRevert(PhiFactory.EndTimeInPast.selector);
        factory.updateArtSettings(artId, "ipfs://nope", address(this), 1000, 0, 0, block.timestamp - 1, false);

        factory.updateArtSettings(artId, "ipfs://refreshed", address(this), 1000, 0, 0, block.timestamp, true);
        (
            ,
            ,
            ,
            ,
            ,
            ,
            uint256 endTime,
            uint256 minted,
            bool soul,
            string memory uri
        ) = factory.arts(artId);
        assertEq(endTime, block.timestamp, "minimum endTime stored");
        assertEq(minted, 500, "refresh does not mint");
        assertTrue(soul, "soulBounded updated");
        assertEq(uri, "ipfs://refreshed", "uri updated");

        vm.expectRevert(PhiFactory.ArtEnded.selector);
        factory.claim(artId, address(0xBEEF), 500);
        assertEq(art.balanceOf(address(0xBEEF), artId), 0, "no residual mint at now");
        assertEq(factory.numberMintedOf(artId), 500, "supply unchanged at now");

        uint256 openedAt = block.timestamp;
        uint256 future = openedAt + 7 days;
        factory.updateArtSettings(artId, "ipfs://open", address(this), 1000, 0, openedAt, future, false);
        vm.warp(future - 1);
        factory.claim(artId, address(0xCAFE), 10);
        assertEq(art.balanceOf(address(0xCAFE), artId), 10, "honest mint before endTime");
        assertEq(factory.numberMintedOf(artId), 510, "minted 10 more");

        vm.warp(future);
        vm.expectRevert(PhiFactory.ArtEnded.selector);
        factory.claim(artId, address(0xCAFE), 1);
        assertEq(art.balanceOf(address(0xCAFE), artId), 10, "end timestamp itself is closed");
        assertEq(factory.numberMintedOf(artId), 510, "no mint on the end timestamp");
    }
}
