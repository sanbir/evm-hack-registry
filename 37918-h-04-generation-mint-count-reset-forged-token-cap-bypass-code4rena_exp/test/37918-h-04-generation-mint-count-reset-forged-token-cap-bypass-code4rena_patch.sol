// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TraitForgeNft._incrementGeneration
// no longer writes generationMintCounts[currentGeneration] = 0, as the Code4rena H-04
// recommendation asks. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/37918-h-04-generation-mint-count-reset-forged-token-cap-bypass-code4rena.sol";

// Patch verification for finding 37918 (TraitForge H-04: generation rollover resets the
// count of entities forged into the next generation).
// The control (the cap is bypassed on the original code) is the PoC's own test,
// test/37918-h-04-generation-mint-count-reset-forged-token-cap-bypass-code4rena_exp.sol.
//
// Run offline: forge test --offline -vv
contract GenerationCounterResetPatchTest is Test {
    /// Same run, patched NFT: the rollover keeps generation 2's count of 1 (the forged
    /// token), so the exploit's check that the counter was wiped fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        TraitForgeNft nft = exploit.nft();

        vm.expectRevert(bytes("counter was not reset"));
        exploit.run();

        // The whole run was rolled back: no entity exists in any generation.
        assertEq(nft.totalMinted(), 0, "nothing minted");
        assertEq(nft.currentGeneration(), 1, "still generation 1");
        assertEq(nft.generationEntityCounts(2), 0, "no generation-2 entity");
    }

    /// The same sequence without the exploit's assertions (forge, then six mints) on the
    /// patched NFT: the forged token is counted, generation 2 closes after two ordinary
    /// mints, and it holds exactly maxTokensPerGen entities. The sixth mint lands in gen 3.
    function test_patched_forgedEntityCountsTowardCap() public {
        TraitForgeNft nft = new TraitForgeNft();

        uint256 forged = nft.forge();
        assertEq(nft.tokenGeneration(forged), 2, "forged into generation 2");
        assertEq(nft.generationMintCounts(2), 1, "pre-forged count");

        nft.mintToken();
        nft.mintToken();
        nft.mintToken();
        assertEq(nft.currentGeneration(), 2, "generation 1 filled");
        assertEq(nft.generationMintCounts(2), 1, "rollover keeps the forged entity");

        nft.mintToken();
        nft.mintToken();
        assertEq(nft.currentGeneration(), 3, "generation 2 closes after two mints");
        uint256 sixth = nft.mintToken();
        assertEq(nft.tokenGeneration(sixth), 3, "sixth mint is generation 3");

        assertEq(nft.generationEntityCounts(1), 3, "gen 1 at cap");
        assertEq(nft.generationEntityCounts(2), 3, "gen 2 at cap, forged token included");
        assertLe(nft.generationEntityCounts(2), nft.maxTokensPerGen(), "cap holds");
        assertEq(nft.generationMintCounts(2), nft.generationEntityCounts(2), "counter matches entities");
        console2.log("gen2 entities (patched)", nft.generationEntityCounts(2));
    }

    /// Plain minting without forging is unchanged: each generation takes exactly
    /// maxTokensPerGen tokens and the counter of a fresh generation starts at zero.
    function test_patched_mintingRollsOverAtCap() public {
        TraitForgeNft nft = new TraitForgeNft();
        for (uint256 i = 0; i < 7; i++) {
            nft.mintToken();
        }
        assertEq(nft.generationEntityCounts(1), 3, "gen 1");
        assertEq(nft.generationEntityCounts(2), 3, "gen 2");
        assertEq(nft.generationEntityCounts(3), 1, "gen 3");
        assertEq(nft.generationMintCounts(3), 1, "fresh generation counted from zero");
        assertEq(nft.currentGeneration(), 3, "generation 3 active");
        assertEq(nft.tokenGeneration(7), 3, "token 7 in gen 3");
    }
}
