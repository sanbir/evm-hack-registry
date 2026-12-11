// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TraitForgeNft.burn() only
// subtracts the token's entropy from the airdrop ledger when the caller is the token's
// initial owner, the check TraitForge shipped in TraitForge/traitforge-contracts.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/37916-h-02-griefing-attack-on-sellers-airdrop-benefits-code4rena-t.sol";

// Patch verification for finding 37916 (C4 2024-07 TraitForge H-02, griefing of the
// seller's airdrop allocation). The control (the attack succeeds on the original code)
// is the PoC's own test, test/37916-h-02-griefing-attack-on-sellers-airdrop-benefits-code4rena-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract GriefAirdropPatchTest is Test {
    /// Same attack, patched burn(): the buyer's burn no longer touches the seller's airdrop
    /// amount, so the Exploit's own harm check reverts and the seller keeps all 1000.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Airdrop airdrop = exp.airdrop();
        SellerActor seller = exp.seller();

        vm.expectRevert(bytes("harm: seller airdrop not slashed"));
        exp.run();

        // Re-run the attack's steps outside the reverting harness to assert the end state.
        TraitForgeNft nft = exp.nft();
        BuyerActor buyer = exp.buyer();
        uint256 id = nft.mint(address(seller), 1000);
        seller.transferOut(address(buyer), id);
        buyer.griefBurn(id);

        assertEq(nft.ownerOf(id), address(0), "token burned");
        assertEq(airdrop.userInfo(address(seller)), 1000, "seller keeps its airdrop allocation");
        assertEq(airdrop.totalValue(), 1000, "airdrop total intact");
    }

    /// The minter burning its own token still gives up that token's airdrop entropy,
    /// as the docs intend ("If they nuke, that allocation given by the entity is removed").
    function test_patched_minterSelfBurnStillRemovesOwnAirdrop() public {
        Airdrop airdrop = new Airdrop();
        TraitForgeNft nft = new TraitForgeNft(airdrop);

        uint256 id1 = nft.mint(address(this), 500);
        uint256 id2 = nft.mint(address(this), 300);
        assertEq(airdrop.userInfo(address(this)), 800, "both mints credited");

        nft.burn(id1);
        assertEq(airdrop.userInfo(address(this)), 300, "own burn removes that token's entropy");
        assertEq(airdrop.totalValue(), 300, "total follows");
        assertEq(nft.ownerOf(id1), address(0), "token burned");
        assertEq(nft.ownerOf(id2), address(this), "other token untouched");
    }

    /// Transfers and buyer burns still work; only the airdrop subtraction is skipped.
    function test_patched_buyerCanStillBurn() public {
        Airdrop airdrop = new Airdrop();
        TraitForgeNft nft = new TraitForgeNft(airdrop);
        SellerActor seller = new SellerActor(nft);
        BuyerActor buyer = new BuyerActor(nft);

        uint256 id = nft.mint(address(seller), 700);
        seller.transferOut(address(buyer), id);
        assertEq(nft.ownerOf(id), address(buyer), "transferred");

        buyer.griefBurn(id);
        assertEq(nft.ownerOf(id), address(0), "buyer burned the token");
        assertEq(nft.tokenEntropy(id), 0, "entropy cleared");
        assertEq(airdrop.userInfo(address(seller)), 700, "seller's allocation untouched");
        assertEq(airdrop.userInfo(address(buyer)), 0, "buyer never had one");
    }
}
