// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.depositMaker()
// now values the deposit at the larger of the spot price and the TWAP price, as Ammplify
// did for the fee-equivalent liquidity (AmmplifyPublic commit 79ab2f9). manipulate() (the
// model's Uniswap swap) also writes the pool's oracle observation the way Uniswap V3 does:
// once per block, with the price from before the swap. Everything else, including the
// Exploit and the attack it runs, is byte-for-byte the vulnerable file.
import "../patch/src/test/63167-ammplify-maker-spot-price.sol";

// Patch verification for finding 63167 (Ammplify maker spot-price manipulation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63167-ammplify-maker-spot-price_exp.sol.
//
// Run offline: forge test --offline -vv
contract Ammplify63167PatchTest is Test {
    /// Same attack, patched code: the swap to price 1 moves the spot price but not the
    /// TWAP, so the 100-unit maker deposit is still valued at the fair price 100.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();
        assertEq(bug.spotPrice(), 100, "setup: fair spot price");

        e.attack();

        assertEq(bug.spotPrice(), 1, "the attacker did move the spot price");
        assertEq(bug.twapPrice(), 100, "the TWAP keeps the pre-swap price");
        assertEq(bug.liquidity(), 100, "the deposit itself went through");
        assertFalse(e.success(), "deposit was not valued at the manipulated price");

        // The same deposit, priced again in the same block, is still valued at 100 per unit.
        assertEq(bug.depositMaker(100), 100 * 100, "deposit valued at the fair price, not 100 * 1");
    }

    /// Honest flow: with no manipulation a maker deposit is valued at the spot price,
    /// and a real price move becomes the TWAP in the next block.
    function test_patched_depositValuedAtFairPrice() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();

        assertEq(bug.depositMaker(50), 50 * 100, "no manipulation: valued at spot 100");
        assertEq(bug.liquidity(), 50, "liquidity recorded");

        // A real price move to 150: within the same block the spot already counts (it is higher).
        bug.manipulate(150);
        assertEq(bug.depositMaker(10), 10 * 150, "valued at the higher of spot and TWAP");

        // A real move down to 80, then a later block: the oracle now carries 80 too.
        vm.roll(block.number + 1);
        bug.manipulate(80);
        assertEq(bug.twapPrice(), 150, "next block's observation records the pre-swap price");
        vm.roll(block.number + 1);
        bug.manipulate(80);
        assertEq(bug.twapPrice(), 80, "once the move has settled, the TWAP follows it");
        assertEq(bug.depositMaker(10), 10 * 80, "a settled price move is honoured");
        assertEq(bug.liquidity(), 70, "all deposits recorded");
    }
}
