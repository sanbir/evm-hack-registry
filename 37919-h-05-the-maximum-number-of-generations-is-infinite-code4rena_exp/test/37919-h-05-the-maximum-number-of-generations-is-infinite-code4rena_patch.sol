// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): mintToken() rolls the
// generation over before minting, only when the token about to be minted needs a new
// generation, and _incrementGeneration() refuses to open a generation past
// maxGeneration -- the fix TraitForge shipped in traitforge-contracts. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {TraitForgeNft, Exploit} from "../patch/src/test/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena.sol";

// Patch verification for finding 37919 ([H-05] the maximum number of generations is
// infinite). The control (the cap is breached on the original code) is the PoC's own
// test, test/37919-h-05-the-maximum-number-of-generations-is-infinite-code4rena_exp.sol.
//
// Run offline: forge test --offline -vv
contract InfiniteGenerationsPatchTest is Test {
    /// Same attack, patched NFT: minting the intended supply no longer pushes the
    /// generation past the cap, so the Exploit's own check reverts and the whole run
    /// (every mint in it) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        TraitForgeNft nft = exploit.nft();

        vm.expectRevert(bytes("cap not breached as expected"));
        exploit.run();

        // Nothing past the cap was minted (the reverted run minted nothing at all).
        assertEq(nft.getGeneration(), 1, "generation unchanged");
        assertEq(nft.totalMinted(), 0, "no tokens minted");
        assertEq(nft.generationMintCounts(4), 0, "no generation 4 tokens");
    }

    /// The harm itself, step by step on the patched code: the intended supply
    /// (maxGeneration x maxTokensPerGen = 6) can be minted, the next mint reverts,
    /// so supply never exceeds the cap and no generation past maxGeneration opens.
    function test_patched_supplyCappedAtMaxGeneration() public {
        TraitForgeNft nft = new TraitForgeNft();
        uint256 maxGen = nft.maxGeneration();
        uint256 perGen = nft.maxTokensPerGen();
        uint256 intendedMaxSupply = maxGen * perGen;

        for (uint256 i = 0; i < intendedMaxSupply; i++) {
            nft.mintToken();
        }
        assertEq(nft.getGeneration(), maxGen, "still in the last generation");
        assertEq(nft.totalMinted(), intendedMaxSupply, "full intended supply minted");

        vm.expectRevert(bytes("Maximum generation reached"));
        nft.mintToken();

        assertEq(nft.getGeneration(), maxGen, "no generation past the cap");
        assertEq(nft.totalMinted(), intendedMaxSupply, "supply capped");
        assertEq(nft.generationMintCounts(maxGen + 1), 0, "no tokens in generation maxGen + 1");
    }

    /// Honest minting still works: every generation fills to exactly maxTokensPerGen,
    /// tokens go to the minter and the generation advances 1 -> 2 -> 3 on schedule.
    function test_patched_mintingFillsEveryGeneration() public {
        TraitForgeNft nft = new TraitForgeNft();
        uint256 maxGen = nft.maxGeneration();
        uint256 perGen = nft.maxTokensPerGen();

        for (uint256 gen = 1; gen <= maxGen; gen++) {
            for (uint256 j = 0; j < perGen; j++) {
                nft.mintToken();
                assertEq(nft.getGeneration(), gen, "token minted into the expected generation");
            }
            assertEq(nft.generationMintCounts(gen), perGen, "generation filled exactly");
        }
        assertEq(nft.totalMinted(), maxGen * perGen, "total supply");
        assertEq(nft.ownerOfToken(1), address(this), "first token owner");
        assertEq(nft.ownerOfToken(maxGen * perGen), address(this), "last token owner");
    }
}
