// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED synthetic file: same Exploit, Minter and TraitForgeNftSmall, but
// TraitForgeNftSmall now inherits the patched TraitForgeNft
// (patch/src/src/traitforge/contracts/TraitForgeNft/TraitForgeNft.sol), whose
// mintWithBudget no longer guards on the global _tokenIds counter.
import {
    Exploit,
    Minter,
    TraitForgeNftSmall,
    TraitForgeNft
} from "../patch/src/test/37915-h-01-wrong-minting-logic-based-on-total-token-count-across-g.sol";
import {EntropyGenerator} from "src/traitforge/contracts/EntropyGenerator/EntropyGenerator.sol";
import {EntityForging} from "src/traitforge/contracts/EntityForging/EntityForging.sol";
import {Airdrop} from "src/traitforge/contracts/Airdrop/Airdrop.sol";
import {NukeFund} from "src/traitforge/contracts/NukeFund/NukeFund.sol";

/// The control (mintWithBudget minting 0 tokens in generation 2 on the original code) is
/// the PoC's own tests: test/37915-…_exp.sol (full-size contract, 1 ETH budget) and the
/// Playground's Exploit in test/37915-….sol (cap 3, 20-token budget). Both still pass.
contract PoC_37915_Patch is Test {
    // Storage slots from `forge inspect TraitForgeNft storage-layout` (unchanged by the patch).
    uint256 internal constant SLOT_GEN_MINT_COUNTS = 27; // generationMintCounts mapping
    uint256 internal constant SLOT_TOKEN_IDS = 30; // private _tokenIds

    bytes32[] internal EMPTY_PROOF; // whitelist window closed -> proof unused

    receive() external payable {}

    function setUp() public {
        // Same chain context as the Playground run (EntropyGenerator reads blockhash(n-1)).
        vm.roll(20_000_000);
        vm.warp(1_700_000_000);
    }

    /// Same Exploit, same run(), same 1 ETH: on the patched NFT mintWithBudget mints in
    /// generation 2, so the PoC's own `require(gen2MintedByBudget == 0)` fails and run()
    /// reverts. The same steps replayed directly show the batch really is minted.
    function test_patched_exploitBlocked() public {
        Exploit ex = new Exploit();
        vm.deal(address(this), 10 ether);

        vm.expectRevert(bytes("BUG NOT REPRODUCED: mintWithBudget minted in generation 2"));
        ex.run{value: 1 ether}();

        // Replay run() step by step (same contracts, same budget formula) to measure it.
        TraitForgeNftSmall nft = ex.nft();
        Minter filler = ex.filler();
        for (uint256 i = 0; i < 4; i++) {
            uint256 p = nft.calculateMintPrice();
            filler.mint{value: p}(nft, p);
        }
        assertEq(nft.currentGeneration(), 2, "reached generation 2");
        assertEq(nft.generationMintCounts(2), 1, "one gen-2 token minted so far");

        uint256 price = nft.calculateMintPrice();
        uint256 budget = price * 20;
        uint256 ethBefore = address(this).balance;
        nft.mintWithBudget{value: budget}(EMPTY_PROOF);
        uint256 minted = nft.balanceOf(address(this));
        uint256 spent = ethBefore - address(this).balance;

        assertEq(nft.generationMintCounts(2), 3, "the batch filled generation 2");
        assertGt(nft.currentGeneration(), 2, "and carried on into the next generations");
        assertGe(minted, 19, "the budget buys ~20 tokens instead of 0");
        assertLt(budget - spent, nft.calculateMintPrice(), "only the unspendable remainder is refunded");
        emit log_named_uint("tokens minted by mintWithBudget (patched)", minted);
        emit log_named_uint("generation reached", nft.currentGeneration());
        emit log_named_decimal_uint("budget (ETH)", budget, 18);
        emit log_named_decimal_uint("refunded (ETH)", budget - spent, 18);
    }

    // ---------------------------------------------------------------------------------
    // Full-size contract (maxTokensPerGen = 10,000), wired as in production.
    // ---------------------------------------------------------------------------------
    function _deployFull() internal returns (TraitForgeNft nft) {
        nft = new TraitForgeNft();
        EntropyGenerator entropy = new EntropyGenerator(address(nft));
        EntityForging forging = new EntityForging(address(nft));
        Airdrop airdrop = new Airdrop();
        NukeFund nukeFund = new NukeFund(address(nft), address(airdrop), payable(address(0xDe7)), payable(address(0xDa0)));
        nft.setEntropyGenerator(address(entropy));
        nft.setEntityForgingContract(address(forging));
        nft.setAirdropContract(address(airdrop));
        nft.setNukeFundContract(payable(address(nukeFund)));
        entropy.transferOwnership(address(nft));
        airdrop.transferOwnership(address(nft));
        nft.setWhitelistEndTime(0);
    }

    function _tokenIds(TraitForgeNft nft) internal view returns (uint256) {
        return uint256(vm.load(address(nft), bytes32(SLOT_TOKEN_IDS)));
    }

    /// The PoC_37915 scenario on the patched contract: generation 1 full, generation 2
    /// open, a user batch-mints with 1 ETH. The original code mints 0; the patch mints
    /// as many as the budget buys, all in generation 2.
    function test_patched_mintWithBudgetMintsInGenerationTwo() public {
        TraitForgeNft nft = _deployFull();
        uint256 maxPerGen = nft.maxTokensPerGen();
        vm.store(address(nft), bytes32(SLOT_TOKEN_IDS), bytes32(maxPerGen - 1));
        vm.store(address(nft), keccak256(abi.encode(uint256(1), SLOT_GEN_MINT_COUNTS)), bytes32(maxPerGen - 1));
        for (uint256 i = 0; i < 2; i++) {
            uint256 p0 = nft.calculateMintPrice();
            vm.deal(address(this), p0);
            nft.mintToken{value: p0}(EMPTY_PROOF); // fills gen 1, then crosses into gen 2
        }
        assertEq(nft.currentGeneration(), 2);
        assertEq(_tokenIds(nft), maxPerGen + 1, "global counter already above maxTokensPerGen");

        // Expected count and cost from the generation-2 price curve (count starts at 1).
        uint256 budget = 1 ether;
        uint256 expectMinted;
        uint256 expectSpent;
        uint256 p = nft.calculateMintPrice();
        while (expectSpent + p <= budget) {
            expectSpent += p;
            expectMinted++;
            p = nft.startPrice() + nft.priceIncrement() * (1 + expectMinted);
        }

        address user = address(0xA11CE);
        vm.deal(user, budget);
        vm.prank(user);
        nft.mintWithBudget{value: budget}(EMPTY_PROOF);

        uint256 minted = nft.balanceOf(user);
        assertEq(minted, expectMinted, "mints what 1 ETH buys at the rising gen-2 price");
        assertGt(minted, 100);
        assertEq(nft.generationMintCounts(2), 1 + minted, "all of them in generation 2");
        assertEq(nft.currentGeneration(), 2, "no generation skipped");
        assertEq(user.balance, budget - expectSpent, "exact change refunded");
        assertEq(nft.getTokenGeneration(maxPerGen + 2), 2);
        emit log_named_uint("gen-2 tokens minted with 1 ETH (patched)", minted);
    }

    /// Honest generation-1 batch: same behaviour as before the patch (budget spent at the
    /// rising per-token price, exact change refunded, counters move together).
    function test_patched_mintWithBudgetGenerationOne() public {
        TraitForgeNft nft = _deployFull();
        address user = address(0xB0B);
        uint256 budget = 0.1 ether;

        // Expected count and cost from the price curve.
        uint256 expectMinted;
        uint256 expectSpent;
        uint256 p = nft.startPrice();
        while (expectSpent + p <= budget) {
            expectSpent += p;
            expectMinted++;
            p = nft.startPrice() + nft.priceIncrement() * expectMinted;
        }

        vm.deal(user, budget);
        vm.prank(user);
        nft.mintWithBudget{value: budget}(EMPTY_PROOF);

        assertEq(nft.balanceOf(user), expectMinted, "minted what the budget buys");
        assertEq(user.balance, budget - expectSpent, "exact change refunded");
        assertEq(nft.generationMintCounts(1), expectMinted);
        assertEq(_tokenIds(nft), expectMinted);
        assertEq(nft.currentGeneration(), 1);
        emit log_named_uint("gen-1 tokens minted with 0.1 ETH", expectMinted);
    }
}
