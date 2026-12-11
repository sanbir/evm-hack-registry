// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contract (patch/fix.diff): before the uint256 amount is
// narrowed to uint160 for the Permit2 pull, run() requires it to fit, the check Oku added
// in commit 17332a8 ("safe cast"). Everything else is byte-for-byte the vulnerable file.
import "../patch/src/test/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok.sol";

// Patch verification for finding 44371 (uint256 amountIn silently truncated to uint160).
// The control (the truncation happens on the original code) is the PoC's own test,
// test/44371-h-1-unsafe-type-casting-in-token-amount-handling-sherlock-ok_exp.sol.
//
// Run offline: forge test --offline -vv

/// The fixed statement on its own, with the amount as a parameter. The PoC's model has
/// no honest entry point (run() always books type(uint160).max + 7), so the in-range
/// behaviour of the guard is checked here with the exact expression from the patch.
contract CheckedPull {
    function pull(uint256 amountIn) external pure returns (uint160) {
        require(amountIn < type(uint160).max, "uint160 overflow");
        return uint160(amountIn);
    }
}

contract Finding44371PatchTest is Test {
    /// Same run, patched code: the oversized amount is rejected before the cast, so no
    /// order is booked for 2^160 + 6 while only 6 units are pulled.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("uint160 overflow"));
        e.run();

        // Nothing was booked: no requested amount, nothing pulled, no mismatch recorded.
        assertEq(e.requested(), 0, "no order amount booked");
        assertEq(uint256(e.pulled()), 0, "nothing pulled");
        assertFalse(e.harmed(), "no requested/pulled mismatch");
        console2.log("requested that the vulnerable run booked", uint256(type(uint160).max) + 7);
        console2.log("pulled by the vulnerable run", uint256(uint160(uint256(type(uint160).max) + 7)));
    }

    /// Amounts that fit are pulled in full: the guard only rejects values the uint160
    /// Permit2 amount cannot represent (the protocol's strict `<` also rejects exactly
    /// type(uint160).max, about 1.46e48 units, more than any token supply).
    function test_patched_inRangeAmountsPulledInFull() public {
        CheckedPull c = new CheckedPull();
        assertEq(uint256(c.pull(0)), 0, "zero");
        assertEq(uint256(c.pull(1)), 1, "one");
        assertEq(uint256(c.pull(1_000_000e18)), 1_000_000e18, "1M tokens at 18 decimals");
        assertEq(uint256(c.pull(uint256(type(uint160).max) - 1)), uint256(type(uint160).max) - 1, "largest accepted");

        vm.expectRevert(bytes("uint160 overflow"));
        c.pull(type(uint160).max);
        vm.expectRevert(bytes("uint160 overflow"));
        c.pull(uint256(type(uint160).max) + 7); // the PoC's amount
    }

    /// The fix is applied before any state is written: the patched run is rolled back
    /// whole every time it is tried.
    function test_patched_rejectedRunLeavesNoState() public {
        Exploit e = new Exploit();
        for (uint256 i; i < 2; ++i) {
            vm.expectRevert(bytes("uint160 overflow"));
            e.run();
        }
        assertEq(e.requested(), 0, "requested");
        assertEq(uint256(e.pulled()), 0, "pulled");
        assertFalse(e.harmed(), "harmed");
    }
}
