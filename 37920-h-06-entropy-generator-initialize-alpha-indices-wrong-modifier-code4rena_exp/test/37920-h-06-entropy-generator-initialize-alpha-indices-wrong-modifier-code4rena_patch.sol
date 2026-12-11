// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// EntropyGenerator.initializeAlphaIndices() is guarded by onlyAllowedCaller instead of
// onlyOwner, the change TraitForge shipped after the Code4rena audit. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import {
    EntropyGenerator,
    TraitForgeNft,
    Exploit
} from "../patch/src/test/37920-h-06-entropy-generator-initialize-alpha-indices-wrong-modifier-code4rena.sol";

// Patch verification for finding 37920 (TraitForge H-06, wrong modifier on
// initializeAlphaIndices). The control (the generation-boundary mint reverts on the
// original code) is the PoC's own test,
// test/37920-h-06-entropy-generator-initialize-alpha-indices-wrong-modifier-code4rena_exp.sol.
//
// Run offline: forge test --offline -vv
contract InitializeAlphaIndicesPatchTest is Test {
    /// Same run, patched EntropyGenerator: the NFT's rollover call is accepted, the mint
    /// succeeds, so the run's assertion that the mint reverted fails. The DoS is gone.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        TraitForgeNft nft = exploit.nft();
        EntropyGenerator entropy = exploit.entropy();
        assertEq(entropy.allowedCaller(), address(nft), "setup: NFT is the allowed caller");

        vm.expectRevert(bytes("mint unexpectedly succeeded"));
        exploit.run();

        // The run was rolled back as a whole (its own require reverted).
        assertEq(nft.totalMinted(), 0, "rolled back");
        assertEq(nft.currentGeneration(), 1, "rolled back");

        // The mint the run attempted now goes through for any user: the generation
        // advances and the NFT re-initializes the alpha indices.
        address user = makeAddr("user");
        vm.prank(user);
        nft.mintToken();
        assertEq(nft.totalMinted(), 1, "capped mint succeeded");
        assertEq(nft.currentGeneration(), 2, "generation rolled over");
        assertEq(entropy.alphaIndexVersion(), 1, "alpha indices initialized by the NFT");
    }

    /// Minting keeps working across several generation boundaries: every rollover calls
    /// initializeAlphaIndices from the NFT and succeeds.
    function test_patched_mintAcrossGenerationRollovers() public {
        Exploit exploit = new Exploit();
        TraitForgeNft nft = exploit.nft();
        EntropyGenerator entropy = exploit.entropy();

        for (uint256 i = 0; i < 3; i++) {
            nft.mintToken();
        }
        assertEq(nft.totalMinted(), 3, "three mints");
        assertEq(nft.currentGeneration(), 4, "three rollovers");
        assertEq(entropy.alphaIndexVersion(), 3, "indices re-initialized at each rollover");
    }

    /// The function is still restricted: only the allowed caller (the NFT) may run it.
    /// Neither an arbitrary account nor the owner can call it directly, as in TraitForge's
    /// fixed EntropyGenerator.
    function test_patched_onlyAllowedCallerCanInitialize() public {
        Exploit exploit = new Exploit();
        EntropyGenerator entropy = exploit.entropy();

        vm.prank(makeAddr("stranger"));
        vm.expectRevert(bytes("caller is not allowed"));
        entropy.initializeAlphaIndices();

        // The owner (the Exploit contract deployed the generator) is not the allowed caller.
        vm.expectRevert(bytes("caller is not allowed"));
        exploit.ownerInitialize();

        assertEq(entropy.alphaIndexVersion(), 0, "nothing initialized");
    }
}
