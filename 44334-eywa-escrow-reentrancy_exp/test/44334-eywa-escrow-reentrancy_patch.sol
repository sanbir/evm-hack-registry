// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.withdraw()
// carries a nonReentrant lock, the fix EYWA shipped (OpenZeppelin ReentrancyGuard
// on EscrowManager.withdraw / deboost / createLock). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, Vulnerable, IReceiver} from "../patch/src/test/44334-eywa-escrow-reentrancy.sol";

// An honest receiver: the callback does nothing, so a single withdraw completes.
contract QuietReceiver is IReceiver {
    function onWithdraw() external {}

    function withdrawOnce(Vulnerable v) external {
        v.withdraw(address(this));
    }
}

// Patch verification for finding 44334 (reentrancy in the reduced Escrow withdraw).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44334-eywa-escrow-reentrancy_exp.sol.
//
// Run offline: forge test --offline -vv
contract EywaEscrowPatchTest is Test {
    /// Same attack, patched Vulnerable: the callback's nested withdraw hits the lock
    /// and reverts, which unwinds the outer withdraw. withdrawals stays 0.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();
        assertEq(bug.withdrawals(), 0, "setup: no withdrawals yet");

        vm.expectRevert(Vulnerable.ReentrancyGuardReentrantCall.selector);
        e.attack();

        assertEq(bug.withdrawals(), 0, "nested withdraws rolled back");
        assertFalse(e.success(), "attack did not record success");
    }

    /// withdraw() still serves an honest receiver: one call increments once, a later
    /// call is not blocked by the lock, and a receiver that does not re-enter is fine.
    function test_patched_honestWithdrawStillWorks() public {
        Vulnerable v = new Vulnerable();
        QuietReceiver alice = new QuietReceiver();
        QuietReceiver bob = new QuietReceiver();

        alice.withdrawOnce(v);
        assertEq(v.withdrawals(), 1, "first honest withdraw");

        bob.withdrawOnce(v);
        assertEq(v.withdrawals(), 2, "second honest withdraw, lock released");
    }
}
