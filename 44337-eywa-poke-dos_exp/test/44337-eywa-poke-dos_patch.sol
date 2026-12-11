// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.poke() now
// requires the caller to own the token ID, as MixBytes recommended and EYWA fixed.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the attack it runs.
import "../patch/src/test/44337-eywa-poke-dos.sol";

// Patch verification for finding 44337 (EYWA EscrowVoteManagerV1.poke() DoS).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44337-eywa-poke-dos_exp.sol.
//
// Run offline: forge test --offline -vv
contract Poke44337PatchTest is Test {
    /// Same attack, patched poke(): the non-owner's poke reverts, so the vote state
    /// of token 1 is never poisoned.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();
        assertEq(bug.owner(1), address(1), "setup: token 1 belongs to another account");
        assertFalse(bug.blocked(), "setup: state is clean");

        vm.expectRevert(bytes("poke: caller is not the token owner"));
        e.attack();

        assertFalse(bug.blocked(), "vote state not poisoned");
        assertFalse(e.success(), "attack recorded no success");
    }

    /// The owner can still poke their own token, and the state stays clean.
    function test_patched_ownerCanStillPoke() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();

        vm.prank(address(1));
        bug.poke(1);

        assertFalse(bug.blocked(), "owner poke leaves state clean");
    }
}
