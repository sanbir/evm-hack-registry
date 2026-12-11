// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vesting.claim() records the
// claim (index = 1, claimed = true) before it calls out to the receiver, the
// Checks-Effects-Interactions reorder Zap shipped for Sherlock issue #157. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/31192-h-3-reentrancy-in-vestingsolclaim-will-allow-users-to-drain.sol";

/// Receiver that tries to re-enter claim() once and records what happened, without
/// letting a failed re-entry revert the outer claim.
contract ProbeReceiver is IClaimReceiver {
    Vesting public vesting;
    uint256 public reentries;
    bool public nestedClaimSucceeded;
    string public nestedRevertReason;

    constructor(Vesting v) { vesting = v; }

    function reenter() external {
        if (reentries++ > 0) return;
        try vesting.claim(address(this)) {
            nestedClaimSucceeded = true;
        } catch Error(string memory reason) {
            nestedRevertReason = reason;
        }
    }
}

/// Honest receiver: takes the payout callback and does nothing else.
contract HonestReceiver is IClaimReceiver {
    uint256 public callbacks;
    function reenter() external { callbacks++; }
}

// Patch verification for AuditVault finding 31192 (reentrancy in Vesting.claim()).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/31192-h-3-reentrancy-in-vestingsolclaim-will-allow-users-to-drain_exp.sol.
//
// Run offline: forge test --offline -vv
contract VestingReentrancyPatchTest is Test {
    /// Same attack, patched Vesting: the re-entrant claim() hits "already claimed", which
    /// unwinds the whole run(); the second claim never happens.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();

        vm.expectRevert(bytes("already claimed"));
        exploit.run();

        // Nothing was claimed twice: run() was rolled back entirely.
        assertEq(exploit.calls(), 0, "no claim callbacks survived");
        assertFalse(exploit.harmed(), "no double claim");
        assertEq(address(exploit.vesting()), address(0), "run() fully reverted");
    }

    /// A receiver that swallows the failed re-entry shows the claim is booked exactly once:
    /// the nested claim() is rejected and the outer one completes normally.
    function test_patched_reentrantClaimRejected() public {
        Vesting vesting = new Vesting();
        ProbeReceiver probe = new ProbeReceiver(vesting);

        vesting.claim(address(probe));

        assertEq(probe.reentries(), 1, "exactly one payout callback");
        assertFalse(probe.nestedClaimSucceeded(), "nested claim rejected");
        assertEq(probe.nestedRevertReason(), "already claimed", "rejected by the index check");
        assertEq(vesting.index(), 1, "index advanced once");
        assertTrue(vesting.claimed(), "claim recorded");
    }

    /// Honest flow still works: one claim pays out (callback fires once), a second claim
    /// is refused.
    function test_patched_honestClaimWorks() public {
        Vesting vesting = new Vesting();
        HonestReceiver user = new HonestReceiver();

        vesting.claim(address(user));
        assertEq(user.callbacks(), 1, "payout callback fired");
        assertEq(vesting.index(), 1, "index advanced");
        assertTrue(vesting.claimed(), "claim recorded");
        assertEq(vesting.amount(), 100, "vesting amount unchanged");

        vm.expectRevert(bytes("already claimed"));
        vesting.claim(address(user));
    }
}
