// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): transfer assigns
// credit = pending instead of credit += pending, matching StakedCSX._updateReward
// which stores rewards = earned(...) after CSX removed the credit mapping
// (commit 3fe0800). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak.sol";

// Patch verification for finding 44004 (C-01, zero-value transfers re-credit staking rewards).
// The control (credit grows on the original code) is the PoC's own test,
// test/44004-c-01-malicious-users-can-steal-all-staking-rewards-from-stak_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44004PatchTest is Test {
    /// Same run, patched crediting: four zero-value transfers leave credit at 500,
    /// so the exploit's check that credit grew past pending fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.pending(), 500, "setup: pending reward");
        assertEq(e.credit(), 0, "setup: nothing credited yet");

        vm.expectRevert(bytes("reward stable"));
        e.run();

        // The run was rolled back: credit never left 0 and harmed stayed false.
        assertEq(e.credit(), 0, "credit rolled back");
        assertFalse(e.harmed(), "harm flag rolled back");
        assertEq(e.pending(), 500, "pending unchanged");

        // The same four zero-value transfers from a fresh instance book 500 once.
        Exploit e2 = new Exploit();
        e2.transfer(address(1), 0);
        e2.transfer(address(1), 0);
        e2.transfer(address(1), 0);
        e2.transfer(address(1), 0);
        assertEq(e2.credit(), 500, "credited once");
        assertEq(e2.pending(), 500, "pending still 500");
        assertFalse(e2.credit() > e2.pending(), "no inflation");
        console2.log("patched: credit after four transfers", e2.credit());
    }

    /// An honest transfer still books the pending reward, and repeating the
    /// transfer (including a non-zero amount) does not increase the booked credit.
    function test_patched_transferCreditsPendingOnce() public {
        Exploit e = new Exploit();

        e.transfer(address(this), 0);
        assertEq(e.credit(), 500, "first transfer books pending");
        assertEq(e.pending(), 500, "pending unchanged");

        e.transfer(address(this), 1);
        assertEq(e.credit(), 500, "later transfer does not add pending again");

        e.transfer(address(1), 0);
        e.transfer(address(1), 0);
        assertEq(e.credit(), 500, "further zero-value transfers stay at 500");
        assertFalse(e.credit() > e.pending(), "credit never exceeds pending");
    }
}
