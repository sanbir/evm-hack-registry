// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Oracle.updatePrice computes the
// new cumulative in a local and writes cumulativePrice only after the slippage check passes
// (commit-on-success, as Olas' BalancerPriceOracle V2 does). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the calls it makes.
import "../patch/src/test/65739-h-11-cumulativeprice-is-corrupted-when-price-updates-are-rej.sol";

// Patch verification for finding 65739 (Olas BalancerPriceOracle: a rejected update still
// moves cumulativePrice). The control (the corruption happens on the original code) is the
// PoC's own test, test/65739-h-11-cumulativeprice-is-corrupted-when-price-updates-are-rej_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65739PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched oracle: the rejected update at price 200 leaves cumulativePrice at
    /// 10,000, so the exploit's check that it wrote 20,000 fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("rejected update wrote 20000"));
        e.run();

        // The run was rolled back: no corrupted oracle, no marker minted.
        assertEq(address(e.oracle()), address(0), "run rolled back");
        assertEq(address(e.marker()), address(0), "no marker");

        // The same two updates against the patched oracle: the rejected one writes nothing,
        // the accepted one lands on the honest 30,000.
        Oracle oracle = new Oracle();
        assertFalse(oracle.updatePrice(100, 200, 10), "200 is outside 10 percent");
        assertEq(oracle.cumulativePrice(), 10000, "rejected update keeps 10000");
        assertEq(oracle.averagePrice(), 100, "average stays 100");
        assertEq(oracle.lastUpdated(), 0, "lastUpdated unchanged");
        assertTrue(oracle.updatePrice(200, 105, 10), "105 is accepted");
        assertEq(oracle.cumulativePrice(), 30000, "honest cumulative, not 40000");
        console2.log("patched cumulativePrice after reject + accept");
        console2.log(oracle.cumulativePrice());
    }

    /// The patched oracle still accepts in-band prices and advances the TWAP state exactly
    /// like the PoC's commit-on-success reference (OracleFixed), over a mixed sequence of
    /// accepted and rejected updates.
    function test_patched_updatesMatchCommitOnSuccess() public {
        Oracle oracle = new Oracle();
        OracleFixed ref = new OracleFixed();

        // Accepted at once: cumulative 10,000 + 100 * 100, average (20,000 + 10,500) / 300 = 101.
        assertTrue(oracle.updatePrice(100, 105, 10), "105 accepted");
        assertTrue(ref.updatePrice(100, 105, 10), "ref accepted");
        assertEq(oracle.cumulativePrice(), 20000, "cumulative committed");
        assertEq(oracle.averagePrice(), 101, "average updated");
        assertEq(oracle.lastUpdated(), 100, "timestamp updated");

        uint256[5] memory times = [uint256(150), 200, 260, 400, 500];
        uint256[5] memory prices = [uint256(300), 1, 104, 500, 99];
        uint256 accepted;
        for (uint256 i = 0; i < 5; i++) {
            bool a = oracle.updatePrice(times[i], prices[i], 10);
            bool b = ref.updatePrice(times[i], prices[i], 10);
            assertEq(a, b, "same accept decision");
            if (a) accepted += 1;
            assertEq(oracle.cumulativePrice(), ref.cumulativePrice(), "same cumulative");
            assertEq(oracle.averagePrice(), ref.averagePrice(), "same average");
            assertEq(oracle.lastUpdated(), ref.lastUpdated(), "same lastUpdated");
        }
        // 300, 1 and 500 are rejected; 104 and 99 are accepted. Only the accepted intervals count:
        // 20,000 + 101 * 160 = 36,160, then + 101 * 240 = 60,400.
        assertEq(accepted, 2, "two in-band prices accepted");
        assertEq(oracle.cumulativePrice(), 60400, "cumulative from accepted intervals only");
        assertEq(oracle.lastUpdated(), 500, "last accepted timestamp");
        assertEq(oracle.updates(), 6, "every call counted");
    }
}
