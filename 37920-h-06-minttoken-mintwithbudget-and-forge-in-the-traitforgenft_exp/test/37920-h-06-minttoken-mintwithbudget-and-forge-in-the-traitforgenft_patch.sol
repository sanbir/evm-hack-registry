// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): EntropyGenerator.initializeAlphaIndices
// is guarded by onlyAllowedCaller instead of onlyOwner, as the Code4rena H-06 recommendation asks.
// Everything else is the vulnerable file, including TraitForgeNft, the Exploit and its run().
import "../patch/src/test/37920-h-06-minttoken-mintwithbudget-and-forge-in-the-traitforgenft.sol";

// Patch verification for finding 37920 (initializeAlphaIndices is onlyOwner, so the NFT contract
// cannot roll a generation and mintToken / mintWithBudget / forge revert).
// The control (all three entry points revert on the original code) is the PoC's own test,
// test/37920-h-06-minttoken-mintwithbudget-and-forge-in-the-traitforgenft_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37920PatchTest is Test {
    /// Same run, patched EntropyGenerator: the first mint rolls the generation and succeeds, so the
    /// run's check that mintToken reverted fails. The three entry points then all work.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        TraitForgeNft nft = e.nft();
        EntropyGenerator entropy = e.entropy();

        vm.expectRevert(bytes("mintToken should revert"));
        e.run();

        // run() was rolled back. The same three calls now succeed; none is counted as failed.
        assertTrue(nft.tryMint(), "mintToken works");
        assertEq(nft.currentGeneration(), 2, "mint rolled generation 1 -> 2");
        assertTrue(entropy.initialized(), "NFT contract initialized the alpha indices");

        assertTrue(nft.tryMintWithBudget(), "mintWithBudget works");
        assertTrue(nft.tryForge(), "forge works");
        assertEq(nft.failedMints(), 0, "no entry point failed");
        assertEq(nft.currentGeneration(), 4, "each mint filled a generation (cap 1) and opened the next");
        assertEq(nft.generationMintCounts(1), 1, "gen 1 minted");
        assertEq(nft.generationMintCounts(2), 1, "gen 2 minted");
        assertEq(nft.generationMintCounts(3), 1, "gen 3 minted");
        assertEq(nft.priceIncrement(), 1.3 ether, "price increment stepped once per generation");
        console2.log("patched currentGeneration", nft.currentGeneration());
        console2.log("patched failedMints", nft.failedMints());
    }

    /// The access control is still there: only the allowedCaller (the NFT contract) may initialize
    /// the alpha indices. The owner and an outsider are rejected; the owner keeps setAllowedCaller.
    function test_patched_onlyAllowedCallerMayInitialize() public {
        Exploit e = new Exploit();
        TraitForgeNft nft = e.nft();
        EntropyGenerator entropy = e.entropy();
        assertEq(entropy.owner(), address(e), "owner is the deployer");
        assertEq(entropy.allowedCaller(), address(nft), "allowedCaller is the NFT contract");

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("onlyAllowedCaller"));
        entropy.initializeAlphaIndices();

        vm.prank(address(e));
        vm.expectRevert(bytes("onlyAllowedCaller"));
        entropy.initializeAlphaIndices();
        assertFalse(entropy.initialized(), "nobody but the NFT contract initialized");

        vm.prank(address(nft));
        entropy.initializeAlphaIndices();
        assertTrue(entropy.initialized(), "NFT contract may initialize");

        // onlyOwner still guards the setter.
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("onlyOwner"));
        entropy.setAllowedCaller(address(0xBEEF));
        assertEq(entropy.allowedCaller(), address(nft), "allowedCaller unchanged");
    }
}
