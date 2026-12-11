// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingManager.stake() keeps the
// sub-1e10 remainder that L1 cannot book in `hypeBuffer`, and unstakes are paid from that buffer
// first and from L1 only for the rest. This is the fix Kinetiq shipped in e2bac5c. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58596-precision-truncation-on-stake-may-lead-to-improper-accountin.sol";

// Patch verification for finding 58596 (precision truncation on stake → unbacked kHYPE).
// The control (the bug on the original code) is the PoC's own test,
// test/58596-precision-truncation-on-stake-may-lead-to-improper-accountin_exp.sol.
//
// Run offline: forge test --offline -vv
contract KinetiqTruncationPatchTest is Test {
    uint256 constant STAKE_AMOUNT = 15_000_000_000; // 1.5e10, as in the Exploit
    uint256 constant TRUNCATED = 10_000_000_000; // 1e10 reaches L1
    uint256 constant DUST = 5_000_000_000; // 0.5e10 remainder

    /// Same run, patched manager: the full 1.5e10 exit succeeds, so the Exploit's
    /// `require(unstakeFailed, "should be insolvent")` reverts and nothing is left unbacked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakingManager mgr = e.manager();
        L1Hype l1 = e.l1();
        User u = e.user();

        vm.expectRevert(bytes("should be insolvent"));
        e.run{value: STAKE_AMOUNT}();

        // The same stake and full exit, step by step, on the patched manager.
        u.doStake{value: STAKE_AMOUNT}();
        assertEq(mgr.shares(address(u)), STAKE_AMOUNT, "full kHYPE minted");
        assertEq(l1.credited(), TRUNCATED, "L1 books the 1e10 quantum");
        assertEq(mgr.hypeBuffer(), DUST, "remainder kept as buffer");
        assertEq(address(mgr).balance, DUST, "buffer is backed by HYPE held by the manager");
        assertEq(l1.credited() + mgr.hypeBuffer(), mgr.totalStaked(), "every recorded wei is backed");

        assertTrue(u.tryUnstake(STAKE_AMOUNT), "full exit succeeds");
        assertEq(address(u).balance, STAKE_AMOUNT, "user gets the whole 1.5e10 back");
        assertEq(mgr.shares(address(u)), 0, "no unbacked shares remain");
        assertEq(mgr.totalStaked(), 0, "accounting back to zero");
        assertEq(mgr.hypeBuffer(), 0, "buffer spent");
        assertEq(l1.credited(), 0, "L1 drained exactly");
        assertEq(address(mgr).balance, 0, "no dust stranded on the manager");
    }

    /// Honest flow: several unaligned and aligned stakes, partial exits, and a final full exit
    /// by every user. Each user is paid exactly what they staked; L1 + buffer always cover
    /// totalStaked.
    function test_patched_unalignedStakesFullyRedeemable() public {
        L1Hype l1 = new L1Hype();
        StakingManager mgr = new StakingManager(address(l1));
        User a = new User(mgr);
        User b = new User(mgr);

        uint256 amtA = 3 ether + 123_456_789; // remainder 123_456_789
        uint256 amtB = 2e10; // aligned
        uint256 amtA2 = 7_777_777_777; // below one quantum: all of it goes to the buffer

        a.doStake{value: amtA}();
        b.doStake{value: amtB}();
        a.doStake{value: amtA2}();
        assertEq(mgr.hypeBuffer(), 123_456_789 + amtA2, "remainders buffered");
        assertEq(l1.credited(), 3 ether + amtB, "L1 got the aligned parts");
        assertEq(l1.credited() + mgr.hypeBuffer(), mgr.totalStaked(), "fully backed after stakes");

        // Partial exit by b larger than the buffer: buffer first, the rest from L1.
        b.doUnstake(1.5e10);
        assertEq(address(b).balance, 1.5e10, "b partial exit paid");
        assertEq(mgr.hypeBuffer(), 0, "buffer used first");
        assertEq(l1.credited() + mgr.hypeBuffer(), mgr.totalStaked(), "fully backed after partial exit");

        // Everyone exits in full.
        a.doUnstake(amtA + amtA2);
        b.doUnstake(amtB - 1.5e10);
        assertEq(address(a).balance, amtA + amtA2, "a paid in full");
        assertEq(address(b).balance, amtB, "b paid in full");
        assertEq(mgr.totalShares(), 0, "all kHYPE burned");
        assertEq(mgr.totalStaked(), 0, "accounting zero");
        assertEq(l1.credited(), 0, "L1 empty");
        assertEq(address(mgr).balance, 0, "nothing stranded");
    }

    /// Aligned stakes behave exactly as before: everything goes to L1, the buffer stays empty.
    function test_patched_alignedStakeUnchanged() public {
        L1Hype l1 = new L1Hype();
        StakingManager mgr = new StakingManager(address(l1));
        User u = new User(mgr);
        u.doStake{value: 1e10}();
        assertEq(l1.credited(), 1e10);
        assertEq(mgr.hypeBuffer(), 0);
        u.doUnstake(1e10);
        assertEq(mgr.shares(address(u)), 0);
        assertEq(l1.credited(), 0);
        assertEq(address(u).balance, 1e10);
    }
}
