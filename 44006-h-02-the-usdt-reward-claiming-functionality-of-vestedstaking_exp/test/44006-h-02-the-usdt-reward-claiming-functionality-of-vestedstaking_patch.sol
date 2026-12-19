// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): claimRewards snapshots
// vesterBalance instead of contractBalance, the sender-balance snapshot CSX shipped
// in fixes-review commit 3d1ddc42. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/44006-h-02-the-usdt-reward-claiming-functionality-of-vestedstaking.sol";

// Patch verification for finding 44006 (H-02: VestedStaking.claimRewards subtracts
// the contract's USDT balance from the claimant's, so a larger contract balance
// underflows and DoSes the claim).
// The control (the claim is blocked on the original code) is the PoC's own test,
// test/44006-h-02-the-usdt-reward-claiming-functionality-of-vestedstaking_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44006PatchTest is Test {
    /// Same run, patched VestedStaking: beforeBalance is the vester's 2, so the
    /// claim is not marked blocked and the exploit's require(harmed) reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("claim not blocked"));
        e.run();

        // The run was rolled back: no blocked flag and no Proof harm recorded.
        assertFalse(e.harmed(), "harm rolled back");

        // A fresh patched claim with the same 1001 vs 2 balances still succeeds.
        VestedStaking v = new VestedStaking();
        v.claimRewards();
        assertFalse(v.claimBlocked(), "claim not blocked after fix");
        assertEq(v.contractBalance(), 1001, "contract balance unchanged");
        assertEq(v.vesterBalance(), 2, "vester balance unchanged");
    }

    /// An honest claimRewards call still works when the contract holds more USDT
    /// than the vester: claimBlocked stays false and the stored balances are intact.
    function test_patched_claimRewardsStillWorks() public {
        VestedStaking v = new VestedStaking();
        assertEq(v.contractBalance(), 1001, "setup contract balance");
        assertEq(v.vesterBalance(), 2, "setup vester balance");
        assertFalse(v.claimBlocked(), "setup unblocked");

        v.claimRewards();

        assertFalse(v.claimBlocked(), "honest claim succeeds");
        assertEq(v.contractBalance(), 1001, "contract balance after claim");
        assertEq(v.vesterBalance(), 2, "vester balance after claim");

        // A second claim on the same state still succeeds.
        v.claimRewards();
        assertFalse(v.claimBlocked(), "second claim succeeds");
    }
}
