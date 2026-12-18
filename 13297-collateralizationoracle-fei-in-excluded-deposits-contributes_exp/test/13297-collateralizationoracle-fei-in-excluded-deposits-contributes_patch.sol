// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CollateralizationOracle.pcvStats
// no longer skips excluded deposits. Every deposit's resistant balance and FEI are read, the
// fix Fei shipped in "remove excluded deposits" (fei-protocol-core 47566f7, PR #216).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/13297-collateralizationoracle-fei-in-excluded-deposits-contributes.sol";

// Patch verification for finding 13297 (FEI in excluded deposits counted as user-circulating).
// The control (the overstatement happens on the original code) is the PoC's own test,
// test/13297-collateralizationoracle-fei-in-excluded-deposits-contributes_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding13297PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched oracle: the excluded deposit's 3_000e18 FEI is counted as
    /// protocol-controlled, circulating is 3_000e18, and the exploit's check that it
    /// got the inflated 6_000e18 fails. Nothing is marked as misclassified.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CollateralizationOracle stats = e.stats();
        Marker marker = e.marker();

        vm.expectRevert(bytes("circ"));
        e.run();

        // The run was rolled back: no CIRC marked, the oracle's stored figures untouched.
        assertEq(marker.balanceOf(SINK), 0, "no overstatement marked");
        assertEq(stats.userCirculatingFei(), 0, "nothing stored by the reverted run");

        // The same state, read directly: the excluded deposit's FEI is no longer user-circulating.
        (uint256 pcv, uint256 circ, int256 equity, bool valid) = stats.pcvStats();
        assertEq(e.fei().totalSupply(), 10_000 ether, "supply");
        assertEq(circ, 3_000 ether, "circulating = 10_000 - 4_000 - 3_000");
        assertEq(stats.countedFei(), 7_000 ether, "both deposits' FEI counted");
        assertEq(pcv, 11_000 ether, "both deposits' collateral counted at $1");
        assertEq(equity, int256(8_000 ether), "equity = 11_000 - 3_000");
        assertTrue(valid, "valid");
        assertEq(stats.skipped(), 0, "no deposit skipped");
        console2.log("patched userCirculatingFei");
        console2.log(circ);
        console2.log("patched protocolEquity");
        console2.log(uint256(equity));
    }

    /// The patched oracle still tracks honest supply changes: FEI minted to a user is
    /// user-circulating one for one, FEI held by deposits never is, and the circulating
    /// figure agrees with the PoC's own control computation.
    function test_patched_circulatingTracksUserSupply() public {
        Exploit e = new Exploit();
        CollateralizationOracle stats = e.stats();
        Fei fei = e.fei();

        (, uint256 circ0, int256 eq0,) = stats.pcvStats();
        (uint256 controlCirc,) = stats.pcvStatsFixed();
        assertEq(circ0, controlCirc, "same circulating as the control");
        assertEq(circ0 + stats.countedFei(), fei.totalSupply(), "circulating + deposit FEI = supply");

        // A user mints 1_000e18 FEI: circulating rises by exactly that, equity falls by it.
        fei.mint(address(0xCAFE), 1_000 ether);
        (uint256 pcv1, uint256 circ1, int256 eq1, bool valid1) = stats.pcvStats();
        assertEq(circ1, circ0 + 1_000 ether, "new user FEI is circulating");
        assertEq(eq1, eq0 - int256(1_000 ether), "equity falls by the new FEI");
        assertEq(pcv1, 11_000 ether, "PCV unchanged");
        assertTrue(valid1, "valid");

        // Both deposits stay registered; neither is skipped.
        assertEq(stats.depositCount(), 2, "two deposits");
        assertEq(stats.skipped(), 0, "no deposit skipped");
        console2.log("circulating before / after a 1000e18 user mint");
        console2.log(circ0);
        console2.log(circ1);
    }
}
