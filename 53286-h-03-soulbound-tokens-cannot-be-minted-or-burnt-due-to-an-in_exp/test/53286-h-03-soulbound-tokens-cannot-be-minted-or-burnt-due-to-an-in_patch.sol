// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GameNFT._update
// reverts "GameNFT: Token is soulbound" only on an owner-to-owner transfer,
// matching the deployed GameNFT check. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/53286-h-03-soulbound-tokens-cannot-be-minted-or-burnt-due-to-an-in.sol";

/// @dev The PoC GameNFT has no public transfer. This harness exposes _update so
///      the functionality test can show a soulbound transfer still reverts.
contract GameNFTTransferHarness is GameNFT {
    function transferFrom(address from, address to, uint256 tokenId) external {
        require(_ownerOf(tokenId) == from, "not owner");
        _update(to, tokenId, msg.sender);
    }
}

// Patch verification for finding 53286 (soulbound mint and burn bricked by _update).
// The control (the DoS happens on the original code) is the PoC's own test,
// test/53286-h-03-soulbound-tokens-cannot-be-minted-or-burnt-due-to-an-in_exp.sol.
//
// Run offline: cd 53286-h-03-soulbound-tokens-cannot-be-minted-or-burnt-due-to-an-in_exp && forge test --offline -vv
contract Finding53286PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant USER = address(0xBEEF);
    address internal constant OTHER = address(0xCAFE);

    /// Same Exploit, patched GameNFT: mintSoulbound succeeds, so the exploit's
    /// require that token 2 must not exist reverts and no SBLCK is marked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GameNFT nft = e.nft();
        SoulboundDoSMarker marker = e.marker();

        vm.expectRevert(bytes("soulbound token must not exist"));
        e.run();

        // The run rolled back: no DoS marker, and the constructor-deployed NFT
        // still has none of the tokens the exploit tried to mint.
        assertEq(marker.balanceOf(SINK), 0, "no soulbound DoS marked");
        assertEq(marker.totalSupply(), 0, "marker supply stays 0");
        assertEq(nft.rawOwnerOf(1), address(0), "token 1 rolled back");
        assertEq(nft.rawOwnerOf(2), address(0), "token 2 rolled back");
        assertEq(nft.rawOwnerOf(3), address(0), "token 3 rolled back");
        assertEq(e.soulboundMintBlocked(), 0, "mint DoS flag stays 0");
        assertEq(e.soulboundBurnBlocked(), 0, "burn DoS flag stays 0");

        // Same NFT, honest calls after the failed run: soulbound mint and burn work.
        nft.mintSoulbound(USER, 2);
        assertEq(nft.ownerOf(2), USER, "soulbound token 2 minted");
        nft.burn(2);
        assertEq(nft.rawOwnerOf(2), address(0), "soulbound token 2 burnt");
        assertEq(marker.balanceOf(SINK), 0, "sink still empty");
    }

    /// Honest users can mint, transfer and burn: soulbound tokens mint and burn,
    /// a soulbound transfer still reverts, and a normal token still transfers.
    function test_patched_soulboundMintBurnAndTransferStillWork() public {
        GameNFTTransferHarness nft = new GameNFTTransferHarness();

        nft.mintNormal(USER, 1);
        assertEq(nft.ownerOf(1), USER, "normal mint");
        nft.transferFrom(USER, OTHER, 1);
        assertEq(nft.ownerOf(1), OTHER, "normal transfer");

        nft.mintSoulbound(USER, 2);
        assertEq(nft.ownerOf(2), USER, "soulbound mint");
        assertTrue(nft.getDocBoolValue(2, uint256(keccak256("IS_SOULBOUND"))), "flag set");

        vm.expectRevert(bytes("GameNFT: Token is soulbound"));
        nft.transferFrom(USER, OTHER, 2);
        assertEq(nft.ownerOf(2), USER, "soulbound token stays with USER");

        nft.burn(2);
        assertEq(nft.rawOwnerOf(2), address(0), "soulbound burn");

        nft.mintNormal(USER, 3);
        nft.setSoulbound(3, true);
        vm.expectRevert(bytes("GameNFT: Token is soulbound"));
        nft.transferFrom(USER, OTHER, 3);
        nft.burn(3);
        assertEq(nft.rawOwnerOf(3), address(0), "token marked soulbound can still burn");
        assertEq(nft.ownerOf(1), OTHER, "normal token untouched");
    }
}
