// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.heartbeat (the model of
// the heartbeat StrategyLib.getAssets() passes to OracleLib.getPriceAndDecimals) is a configured
// non-zero tolerance of 1 hour instead of a hard-coded 0, as the finding recommends and as Level
// shipped (a per-strategy config.heartbeat). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/63737-level-zero-heartbeat.sol";

// Patch verification for finding 63737 (Level: zero heartBeat makes reward claims revert).
// The control (the claim reverts on the original code) is the PoC's own test,
// test/63737-level-zero-heartbeat_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63737PatchTest is Test {
    /// Same attack, patched contract: the heartbeat is 1 hour, so the claim no longer reverts,
    /// the exploit's low-level call succeeds and it records no denial of service.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();
        assertEq(v.heartbeat(), 1 hours, "setup: heartbeat is a non-zero tolerance");
        assertFalse(v.claimed(), "setup: nothing claimed yet");

        e.attack();

        assertFalse(e.success(), "claim no longer reverts");
        assertTrue(v.claimed(), "the reward claim went through");
        console2.log("patched: heartbeat =", v.heartbeat(), "claimed =", v.claimed());
    }

    /// An honest user claims directly on the patched contract and the claim is recorded.
    function test_patched_userCanClaim() public {
        Vulnerable v = new Vulnerable();
        vm.prank(address(0xA11CE));
        v.claim();
        assertTrue(v.claimed(), "user claim recorded");
    }

    /// The freshness guard itself is unchanged: a zero heartbeat (the original configuration)
    /// still makes the claim revert. heartbeat is slot 0; claimed is slot 1 (no packing).
    function test_patched_guardUnchangedForZeroHeartbeat() public {
        Vulnerable v = new Vulnerable();
        vm.store(address(v), bytes32(uint256(0)), bytes32(uint256(0)));
        assertEq(v.heartbeat(), 0, "heartbeat forced back to 0");
        vm.expectRevert(bytes("zero heartbeat"));
        v.claim();
        assertFalse(v.claimed(), "nothing claimed");
    }
}
