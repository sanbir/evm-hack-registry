// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contract (patch/fix.diff): quote caps the collateral
// delta by closable, not closable * LEVERAGE_BUFFER, as Perennial shipped in
// perennial-v2 PRs 156 and 170. run() still uses the report's numbers and still
// requires the leverage to exceed the buffer.
import "../patch/src/test/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m.sol";

// Patch verification for finding 28949 (maxRedeem uses closable * LEVERAGE_BUFFER).
// The control (the unbounded leverage happens on the original code) is the PoC's
// own test, test/28949-h-2-vault-leverage-can-be-increased-to-any-value-up-to-min-m_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding28949PatchTest is Test {
    /// Same run, patched formula: remaining leverage is 2, not 51, so the
    /// require that the leverage exceeded the buffer reverts and nothing is stored.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(abi.encodeWithSignature("Error(string)", "leverage bounded"));
        e.run();

        assertEq(e.newLeverage(), 0, "rolled back");
        assertFalse(e.harmed(), "not marked");

        (uint256 cap, uint256 lev) = e.quote(100, 100, 49, 2);
        assertEq(cap, 49, "cap is closable, not 98");
        assertEq(lev, 2, "configured leverage");
        assertLe(lev, 2 * 2, "within buffer");
        console2.log("patched cap", cap);
        console2.log("patched leverage", lev);
    }

    /// An honest partial redeem keeps the configured leverage, and a full close
    /// is not capped: the user takes the collateral and the position leverage is 0.
    function test_patched_partialAndFullRedemptions() public {
        Exploit e = new Exploit();

        (uint256 cap, uint256 lev) = e.quote(100, 100, 20, 2);
        assertEq(cap, 20, "partial cap");
        assertEq(lev, 2, "partial leverage stays at target");

        (cap, lev) = e.quote(100, 100, 0, 2);
        assertEq(cap, 0, "nothing redeemed");
        assertEq(lev, 2, "unchanged leverage");

        (cap, lev) = e.quote(80, 100, 20, 2);
        assertEq(cap, 20, "under-levered cap");
        assertEq(lev, 1, "60 * 2 / 80");

        (cap, lev) = e.quote(100, 100, 100, 2);
        assertEq(cap, 100, "full close returns the collateral");
        assertEq(lev, 0, "no position left");

        (cap, lev) = e.quote(100, 100, 150, 2);
        assertEq(cap, 100, "closable above the position is still a full close");
        assertEq(lev, 0, "full close leverage");
        console2.log("full close cap", cap);
    }
}
