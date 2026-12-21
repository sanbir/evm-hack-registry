// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the performance-fee
// line divides by 1e6 * price instead of 1e24, the denominator Mellow shipped in
// flexible-vaults PR #21. Everything else is the vulnerable file, including the
// Exploit and the run it performs. A public calculateFee helper is added so an
// honest report can still be priced after run() starts reverting.
import "../patch/src/test/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher.sol";

// Patch verification for finding 62110 (FeeManager performance fee uses 1e24).
// The control (the mismatch is recorded on the original code) is the PoC's own test,
// test/62110-h-5-incorrect-performance-fee-calculation-in-feemanager-sher_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62110PatchTest is Test {
    /// Same run, patched formula: the fee is 1 share, matching the reference, so
    /// run()'s require(harmed, "fee formula") reverts and no mismatch is stored.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("fee formula"));
        e.run();

        assertEq(e.buggyFee(), 0, "fee write rolled back");
        assertEq(e.correctFee(), 0, "reference write rolled back");
        assertFalse(e.harmed(), "harm flag unset");

        // Same inputs as run(), without the exploit's mismatch require.
        uint256 fee = e.calculateFee(100e18, 90e18, 100, 1e5);
        assertEq(fee, 1, "patched fee is 1 share");
        assertTrue(fee != 100, "not the 1e24 result of 100");
    }

    /// Honest reports still price a performance fee: the PoC inputs yield 1 share,
    /// the protocol unit-test inputs yield 33333333333333333, and a price at the
    /// high-water mark yields 0.
    function test_patched_performanceFeeUsesCurrentPrice() public {
        Exploit e = new Exploit();

        assertEq(e.calculateFee(100e18, 90e18, 100, 1e5), 1, "PoC report: 1 share");
        assertEq(
            e.calculateFee(1 ether, 0.9 ether, 1 ether, 3e5),
            33333333333333333,
            "protocol unit-test shares"
        );
        assertEq(e.calculateFee(100e18, 100e18, 100, 1e5), 0, "price at minPrice: no fee");
        assertEq(e.calculateFee(0, 90e18, 100, 1e5), 0, "minPrice unset: no fee");
        assertEq(e.calculateFee(100e18, 110e18, 100, 1e5), 0, "price above minPrice: no fee");
    }
}
