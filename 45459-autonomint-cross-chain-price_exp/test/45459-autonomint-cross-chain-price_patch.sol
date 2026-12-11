// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.setA() writes
// the new price to both chains' lastEthPrice, the finding's mitigation ("sync the
// lastEthPrice with the other chain"). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/45459-autonomint-cross-chain-price.sol";

// Patch verification for finding 45459 (Autonomint: lastEthPrice is updated only on the
// chain where the CDS deposit/withdraw happens, so the other chain re-counts the same
// ETH price move as a gain/loss).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45459-autonomint-cross-chain-price_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45459PatchTest is Test {
    /// Same attack, patched contract: the price update on chain A reaches chain B too,
    /// so chain B never sees the stale 100 and the 100 -> 200 move is counted once.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();
        assertEq(bug.lastEthPriceA(), 100, "setup: chain A price");
        assertEq(bug.priceB(), 100, "setup: chain B price");

        e.attack();

        // The attack completes but finds no desync.
        assertFalse(e.success(), "no stale price on chain B");
        assertEq(bug.lastEthPriceA(), 200, "chain A recorded the new price");
        assertEq(bug.priceB(), 200, "chain B recorded the same price");

        // A chain-B deposit at the current price 200 computes its gain from priceB():
        // the move already booked on chain A is not booked a second time.
        uint256 currentPrice = 200;
        uint256 reCountedOnB = currentPrice - bug.priceB();
        assertEq(reCountedOnB, 0, "price move counted once");
        console2.log("patched: chain A", bug.lastEthPriceA(), "chain B", bug.priceB());
    }

    /// The patched setA still records every price update (up and down), and after each
    /// one both chains hold the same lastEthPrice.
    function test_patched_priceUpdatesStayInSync() public {
        Vulnerable v = new Vulnerable();
        uint256[4] memory prices = [uint256(3500), 4000, 3000, 3000];
        for (uint256 i = 0; i < prices.length; i++) {
            v.setA(prices[i]);
            assertEq(v.lastEthPriceA(), prices[i], "chain A updated");
            assertEq(v.priceB(), prices[i], "chain B updated");
            assertEq(v.lastEthPriceB(), v.lastEthPriceA(), "chains agree");
        }
    }
}
