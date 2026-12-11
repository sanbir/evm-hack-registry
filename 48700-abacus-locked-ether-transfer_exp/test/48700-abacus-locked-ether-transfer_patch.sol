// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff). The reduced model gains the
// per-trader accounting it collapsed (each trader's positions and the ETH locked behind them,
// plus adjust() for internalAdjustment) with Abacus's fix applied: transferFrom moves the whole
// trader profile, locked ETH included. The Exploit and the attack it runs are byte-for-byte the
// vulnerable file's.
import "../patch/src/test/48700-abacus-locked-ether-transfer.sol";

// Patch verification for finding 48700 (Abacus Vault: transferFrom moved positions but not
// ethLocked, because totalTransferRequested was never computed and stayed 0).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48700-abacus-locked-ether-transfer_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48700PatchTest is Test {
    address constant RECIPIENT = address(0xBEEF);

    /// Same attack, patched contract: the 100 locked behind the position moves to the
    /// recipient with it, so the sender is left with no position and no locked ETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();

        e.attack();

        assertFalse(e.success(), "sender no longer keeps locked ETH for a position it gave away");
        assertEq(v.positions(RECIPIENT), 1, "recipient got the position");
        assertEq(v.positions(address(e)), 0, "sender has no position");
        assertEq(v.ethLockedOf(RECIPIENT), 100, "recipient got the 100 locked behind it");
        assertEq(v.ethLockedOf(address(e)), 0, "sender keeps no locked ETH");
        console2.log("patched: sender ethLocked =", v.ethLockedOf(address(e)));
        console2.log("patched: recipient ethLocked =", v.ethLockedOf(RECIPIENT));
    }

    /// Honest flow: after buying a position from A, B can adjust it, because the ETH locked
    /// behind it came with it (on the original code B's ethLocked was 0 and this underflowed).
    /// A, who sold everything, has nothing left to charge.
    function test_patched_recipientCanAdjustTransferredPosition() public {
        Vulnerable v = new Vulnerable();
        address a = makeAddr("A");
        address b = makeAddr("B");

        v.seed(a);
        vm.prank(a);
        assertEq(v.ethLocked(), 100, "A locked 100");

        v.transferFrom(a, b);

        vm.prank(b);
        assertEq(v.ethLocked(), 100, "B sees the 100");
        vm.prank(b);
        v.adjust(30);
        assertEq(v.ethLockedOf(b), 70, "B's adjustment charged its locked ETH");

        vm.prank(a);
        vm.expectRevert(stdError.arithmeticError);
        v.adjust(1);

        // Moving to a recipient that already holds locked ETH adds to it, nothing is lost.
        address c = makeAddr("C");
        v.seed(c);
        v.transferFrom(b, c);
        assertEq(v.ethLockedOf(c), 170, "C holds its own 100 plus B's 70");
        assertEq(v.ethLockedOf(b), 0);
    }
}
