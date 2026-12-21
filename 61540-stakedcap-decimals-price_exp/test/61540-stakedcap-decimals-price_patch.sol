// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakedCapAdapter.price
// scales by 10 ** decimals, as CAP Labs did in PR #105. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/61540-stakedcap-decimals-price.sol";

// Patch verification for finding 61540 (StakedCapAdapter.price uses decimal counts).
// The control (the mismatch happens on the original code) is the PoC's own test,
// test/61540-stakedcap-decimals-price_exp.sol.
//
// Run offline: forge test --offline -vv
contract DecimalMismatchPatchTest is Test {
    /// Same run, patched adapter: price(2e18, 6, 18) returns 2e6, so the exploit's
    /// check that the two prices differ fails and confirmed stays false.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        StakedCapAdapter adapter = exploit.adapter();

        vm.expectRevert(bytes("decimal mismatch not reproduced"));
        exploit.run();

        assertFalse(exploit.confirmed(), "harm invariant not recorded");
        assertEq(exploit.wrong(), 0, "run rolled back");
        assertEq(exploit.expected(), 0, "run rolled back");
        assertEq(adapter.price(2e18, 6, 18), 2e6, "normalized 6/18 price");
        assertEq(adapter.price(2e18, 6, 18), adapter.correctedPrice(2e18, 6, 18), "matches reference");
    }

    /// Honest callers still get a usable price: same-decimal assets stay unscaled,
    /// and a 6-decimal quote of an 18-decimal raw price is 2e6.
    function test_patched_priceNormalizesHonestQuotes() public {
        StakedCapAdapter adapter = new StakedCapAdapter();

        assertEq(adapter.price(2e18, 18, 18), 2e18, "18/18 leaves the raw price");
        assertEq(adapter.price(2e18, 6, 6), 2e18, "6/6 leaves the raw price");
        assertEq(adapter.price(2e18, 6, 18), 2e6, "18-decimal raw to 6-decimal quote");
        assertEq(adapter.price(2e6, 18, 6), 2e18, "6-decimal raw to 18-decimal quote");
        assertEq(adapter.correctedPrice(2e18, 6, 18), 2e6, "reference still 2e6");
    }
}
