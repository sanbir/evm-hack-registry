// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Collection.partnerFreeMint takes
// the partner token id, requires the caller to own it, and keys the 24h limit (lastMinted)
// by that id, the fix Heurist shipped in zkImagine-NFT commit 7e991225. The Exploit runs the
// same attack; its mint calls only add the partner token id (1) that the new signature needs.
import "../patch/src/test/37688-unrestricted-repeated-minting-via-partner-nft-transfer-explo.sol";

// Patch verification for finding 37688 (repeated partnerFreeMint by moving one partner NFT).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/37688-unrestricted-repeated-minting-via-partner-nft-transfer-explo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37688PatchTest is Test {
    /// Same attack, patched Collection: the second wallet's mint with partner token 1 hits the
    /// per-id 24h limit, so run() reverts and the treasury keeps all 3 reward tokens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Collection collection = e.collection();
        Reward reward = e.reward();
        PartnerNFT partner = e.partner();
        assertEq(reward.balanceOf(address(collection)), 3 ether, "setup: treasury holds 3");

        vm.expectRevert(bytes("24h"));
        e.run();

        assertEq(collection.minted(), 0, "nothing minted");
        assertEq(reward.balanceOf(address(collection)), 3 ether, "treasury keeps 3");
        assertEq(reward.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(partner.ownerOf(1), address(e), "partner token never moved");
        assertEq(e.mintedCount(), 0, "attacker recorded nothing");
    }

    /// Without the revert rolling everything back: a holder mints once, hands partner token 1
    /// to a fresh wallet, and that wallet cannot mint with it within 24h.
    function test_patched_transferDoesNotResetLimit() public {
        PartnerNFT partner = new PartnerNFT();
        Reward reward = new Reward();
        Collection collection = new Collection(partner, reward);
        reward.mint(address(collection), 3 ether);
        partner.mint(address(this), 1);
        vm.warp(1_000_000);

        collection.partnerFreeMint(address(this), 1);
        partner.transfer(address(0xBEEF), 1);

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("24h"));
        collection.partnerFreeMint(address(0xBEEF), 1);

        assertEq(collection.minted(), 1, "one mint for token 1");
        assertEq(reward.balanceOf(address(this)), 1 ether, "one payout");
        assertEq(reward.balanceOf(address(collection)), 2 ether, "rest stays in the treasury");
    }

    /// Honest use still works: the holder of a partner token mints once per 24h with it, a
    /// different partner token mints independently, and only the owner of an id can use it.
    function test_patched_partnerFreeMintStillWorks() public {
        PartnerNFT partner = new PartnerNFT();
        Reward reward = new Reward();
        Collection collection = new Collection(partner, reward);
        reward.mint(address(collection), 5 ether);
        partner.mint(address(this), 1);
        partner.mint(address(0xA11CE), 2);
        vm.warp(1_000_000);

        collection.partnerFreeMint(address(this), 1);
        assertEq(collection.lastMinted(1), 1_000_000, "token 1 stamped");
        assertEq(reward.balanceOf(address(this)), 1 ether, "first mint paid");

        // A second partner token is independent of token 1.
        vm.prank(address(0xA11CE));
        collection.partnerFreeMint(address(0xA11CE), 2);
        assertEq(reward.balanceOf(address(0xA11CE)), 1 ether, "token 2 mint paid");

        // Same token inside 24h: refused.
        vm.expectRevert(bytes("24h"));
        collection.partnerFreeMint(address(this), 1);

        // A caller that does not own the id cannot use it.
        vm.prank(address(0xB0B));
        vm.expectRevert(bytes("partner"));
        collection.partnerFreeMint(address(0xB0B), 1);

        // After 24h the same token mints again, also for its new holder.
        vm.warp(1_000_000 + 1 days);
        partner.transfer(address(0xBEEF), 1);
        vm.prank(address(0xBEEF));
        collection.partnerFreeMint(address(0xBEEF), 1);
        assertEq(reward.balanceOf(address(0xBEEF)), 1 ether, "mint after the window");
        assertEq(collection.minted(), 3, "three legitimate mints");
        assertEq(reward.balanceOf(address(collection)), 2 ether, "treasury paid exactly 3");
    }
}
