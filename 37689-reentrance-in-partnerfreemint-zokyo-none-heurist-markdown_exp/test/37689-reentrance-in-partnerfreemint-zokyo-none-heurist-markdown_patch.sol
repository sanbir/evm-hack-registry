// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Collection.partnerFreeMint()
// writes lastMinted before _safeMint (checks-effects-interactions), the fix Heurist
// shipped in commit a27af000. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {
    Exploit,
    PartnerNFT,
    Reward,
    Collection
} from "../patch/src/test/37689-reentrance-in-partnerfreemint-zokyo-none-heurist-markdown.sol";

// Patch verification for finding 37689 (reentrance in partnerFreeMint).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/37689-reentrance-in-partnerfreemint-zokyo-none-heurist-markdown_exp.sol.
//
// Run offline: forge test --offline -vv

/// An honest contract recipient: accepts the NFT and does nothing in the callback.
contract HonestReceiver {
    Collection public collection;
    uint256 public callbacks;

    constructor(Collection collection_) {
        collection = collection_;
    }

    function onERC721Received(address, address, uint256, bytes calldata) external {
        callbacks += 1;
    }

    function mint() external {
        collection.partnerFreeMint(address(this));
    }
}

contract Finding37689PatchTest is Test {
    /// Same attack, patched Collection: the reentered partnerFreeMint fails the 24h check,
    /// and the revert unwinds the first mint too.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Collection collection = exploit.collection();
        Reward reward = exploit.reward();
        assertEq(reward.balanceOf(address(collection)), 2 ether, "setup: treasury holds 2 RWD");

        vm.expectRevert(bytes("24h"));
        exploit.run();

        // No second mint and no reward paid out: the treasury keeps both tokens.
        assertEq(reward.balanceOf(address(exploit)), 0, "exploit got no reward");
        assertEq(reward.balanceOf(address(collection)), 2 ether, "treasury intact");
        assertEq(collection.minted(), 0, "no NFT minted");
        assertEq(collection.ownerOf(2), address(0), "no second id");
        assertEq(collection.lastMinted(address(exploit)), 0, "stamp rolled back");
    }

    /// A partner holder still mints once per 24h: the first mint pays 1 RWD and stamps
    /// lastMinted, a second mint inside the window reverts, and one after 24h succeeds.
    function test_patched_partnerMintOncePer24h() public {
        vm.warp(1_000_000);
        PartnerNFT partner = new PartnerNFT();
        Reward reward = new Reward();
        Collection collection = new Collection(partner, reward);
        reward.mint(address(collection), 2 ether);
        HonestReceiver receiver = new HonestReceiver(collection);
        partner.mint(address(receiver));

        receiver.mint();
        assertEq(collection.ownerOf(1), address(receiver), "token 1 minted");
        assertEq(reward.balanceOf(address(receiver)), 1 ether, "one payout");
        assertEq(receiver.callbacks(), 1, "callback ran");
        assertEq(collection.lastMinted(address(receiver)), 1_000_000, "stamp written");

        vm.warp(1_000_000 + 1 days - 1);
        vm.expectRevert(bytes("24h"));
        receiver.mint();

        vm.warp(1_000_000 + 1 days);
        receiver.mint();
        assertEq(collection.ownerOf(2), address(receiver), "token 2 after 24h");
        assertEq(reward.balanceOf(address(receiver)), 2 ether, "second payout after 24h");
        assertEq(collection.minted(), 2, "two mints, 24h apart");
    }

    /// Without a partner NFT the mint is still refused.
    function test_patched_nonPartnerRejected() public {
        PartnerNFT partner = new PartnerNFT();
        Reward reward = new Reward();
        Collection collection = new Collection(partner, reward);
        reward.mint(address(collection), 1 ether);
        HonestReceiver receiver = new HonestReceiver(collection);

        vm.expectRevert(bytes("partner"));
        receiver.mint();
        assertEq(reward.balanceOf(address(collection)), 1 ether, "treasury intact");
    }
}
