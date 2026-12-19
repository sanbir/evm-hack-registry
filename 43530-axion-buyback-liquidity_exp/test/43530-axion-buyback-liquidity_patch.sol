// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): burn subtracts the
// requested amount instead of requested * 10, matching AXION's shipped buyback
// sizing (quote the amount needed, then remove only that liquidity). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/43530-axion-buyback-liquidity.sol";

// Patch verification for finding 43530 (AXION buyback burns 10x the requested
// liquidity). The control (the attack succeeds on the original code) is the
// PoC's own test, test/43530-axion-buyback-liquidity_exp.sol.
//
// Run offline: forge test --offline -vv
contract AxionBuybackLiquidityPatchTest is Test {
    /// Same attack, patched victim: burn(10) removes 10, so liquidity is 990
    /// rather than 900 and the exploit's success flag stays false.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();
        assertEq(bug.liquidity(), 1000, "setup: 1000 liquidity");

        e.attack();

        assertFalse(e.success(), "over-burn was not recorded");
        assertEq(bug.liquidity(), 990, "only the requested 10 was burned");
        assertEq(bug.spotPrice(), 1, "spot price unchanged");
    }

    /// An honest caller can still burn a requested amount, and liquidity falls
    /// by exactly that amount.
    function test_patched_burnRemovesRequestedAmount() public {
        Vulnerable bug = new Vulnerable();
        assertEq(bug.liquidity(), 1000, "setup: 1000 liquidity");
        assertEq(bug.spotPrice(), 1, "setup: spot price 1");

        bug.burn(25);
        assertEq(bug.liquidity(), 975, "burn(25) removes 25");

        bug.burn(75);
        assertEq(bug.liquidity(), 900, "burn(75) removes 75");
        assertEq(bug.spotPrice(), 1, "spot price still 1");
    }
}
