// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PowerBook.claim recomputes
// both pools' boosters against the current athBalance before it splits the pot.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// run it performs.
import "../patch/src/test/40668-when-dp2pdtokenathbalance-is-increased-the-power-of-almost.sol";

// Patch verification for finding 40668 (pool boosters go stale when athBalance rises).
// The control (pool A is paid on its stale booster on the original code) is the PoC's
// own test, test/40668-when-dp2pdtokenathbalance-is-increased-the-power-of-almost_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40668PatchTest is Test {
    /// Same run, patched book: the payout uses A's booster at the new ath (4000), so A
    /// gets 4200, the run's check that A was paid 4500 fails and nothing is minted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PowerBook book = e.book();
        Pool poolB = e.poolB();
        Reward reward = e.reward();

        vm.expectRevert(bytes("paid on stale power"));
        e.run();

        // The run was rolled back: no reward minted to pool A.
        assertEq(reward.balanceOf(address(e)), 0, "nothing paid on the stale booster");
        assertEq(e.staleShare(), 0, "no share recorded");

        // The same state the run builds: A 500, B 500 then +500 (ath 1000 -> 1500).
        book.configure(address(e), 500, 1000);
        book.configure(address(poolB), 1000, 1000);
        poolB.stake(500);
        assertEq(book.athBalance(), 1500, "ath");
        assertEq(book.booster(address(e)), 4500, "A's cached booster is still stale before the payout");

        uint256 paid = book.claim(address(e), address(poolB));
        assertEq(book.booster(address(e)), 4000, "A refreshed to 1 + 500/1500 = 4/3");
        assertEq(book.booster(address(poolB)), 6000, "B stays 2");
        assertEq(paid, 4200, "fair share of the 10500 pot");
        assertEq(reward.balanceOf(address(e)), 4200, "A is paid 4200, not 4500");
        console2.log("patched weight A", book.booster(address(e)));
        console2.log("patched share A", paid);
    }

    /// Honest flow: with no ath change the payout is unchanged, the public refresh still
    /// works, and a stake that raises the ath reprices every pool at the next claim.
    function test_patched_claimPaysOnCurrentBoosters() public {
        PowerBook book = new PowerBook();
        Pool poolB = new Pool(address(book));
        Reward reward = book.reward();

        // Same ath for both pools: 4500 vs 6000 of 10500 -> 4500 and 6000, as before the fix.
        book.configure(address(this), 500, 1000);
        book.configure(address(poolB), 1000, 1000);
        assertEq(book.claim(address(this), address(poolB)), 4500, "A, ath unchanged");
        assertEq(book.claim(address(poolB), address(this)), 6000, "B, ath unchanged");
        assertEq(reward.balanceOf(address(this)), 4500, "A paid");
        assertEq(reward.balanceOf(address(poolB)), 6000, "B paid");

        // B lifts the ath to 1500. The next claim of B pays on 6000 vs A's 4000.
        poolB.stake(500);
        assertEq(book.claim(address(poolB), address(this)), 6300, "B: 10500 * 6000 / 10000");
        assertEq(book.booster(address(this)), 4000, "A repriced by B's claim");

        // The public refresh wrapper still works and agrees with claim.
        book.reCalBooster(address(this));
        assertEq(book.booster(address(this)), book.calBooster(500, 1500), "reCalBooster");
        assertEq(book.claim(address(this), address(poolB)), 4200, "A: 10500 * 4000 / 10000");
    }
}
