// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Checker.check derives the
// instant price from the spot instead of from the `center` variable that the TWAP has
// overwritten, as Olas did in LiquidityManagerCore.checkPoolAndGetCenterPrice. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/65730-h-02-variable-overwrite-in-checkpoolandgetcenterprice-create.sol";

// Patch verification for finding 65730 (checkPoolAndGetCenterPrice compares the TWAP with itself).
// The control (the deviation is 0 on the original code) is the PoC's own test,
// test/65730-h-02-variable-overwrite-in-checkpoolandgetcenterprice-create_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65730PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched checker: spot 100 against TWAP 200 now gives a deviation of 100,
    /// so the exploit's check that the gap reads as 0 fails and nothing is marked as missed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("deviation is 0"));
        e.run();

        // The run was rolled back: no checker or marker was left behind, nothing marked.
        assertEq(address(e.checker()), address(0), "run rolled back");
        assertEq(address(e.marker()), address(0), "no marker");

        // The same call on the patched checker reports the real gap and is not accepted.
        Checker c = new Checker();
        uint256 gap = c.check(100 ether, 200 ether);
        assertEq(gap, 100 ether, "spot 100 against twap 200");
        assertEq(c.lastDeviation(), 100 ether, "stored deviation");
        assertEq(c.instantStored(), 100 ether, "instant side is the spot");
        assertEq(c.overwritten(), 200 ether, "center still ends at the TWAP");
        assertFalse(c.accepted(), "gap of 100 is rejected");
        console2.log("patched deviation");
        console2.log(gap);
    }

    /// The patched checker still accepts a spot that sits close to the TWAP, and measures
    /// the gap in both directions, matching the reference CheckerFixed.
    function test_patched_deviationMatchesSpotGap() public {
        Checker c = new Checker();
        CheckerFixed ref = new CheckerFixed();

        assertEq(c.check(200, 200), 0, "spot equals twap");
        assertTrue(c.accepted(), "no gap accepted");

        assertEq(c.check(205, 200), 5, "spot above twap");
        assertTrue(c.accepted(), "gap 5 within 10");

        assertEq(c.check(190, 200), 10, "spot below twap, at the limit");
        assertTrue(c.accepted(), "gap 10 at the limit");

        assertEq(c.check(189, 200), 11, "just over the limit");
        assertFalse(c.accepted(), "gap 11 rejected");

        assertEq(c.check(300 ether, 200 ether), ref.check(300 ether, 200 ether), "same as reference above");
        assertEq(c.check(100 ether, 200 ether), ref.check(100 ether, 200 ether), "same as reference below");
        assertEq(c.counted(), 6, "every call counted");
    }
}
