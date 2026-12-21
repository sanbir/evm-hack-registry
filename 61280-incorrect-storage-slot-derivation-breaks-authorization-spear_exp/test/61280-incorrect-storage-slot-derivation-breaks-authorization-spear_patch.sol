// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _emissarySlot now
// hashes scope + sponsor + lockTag, the packing Uniswap shipped in commit 3caea0b7.
// Everything else is the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/61280-incorrect-storage-slot-derivation-breaks-authorization-spear.sol";

// Patch verification for finding 61280 (emissary slot ignores sponsor).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61280-incorrect-storage-slot-derivation-breaks-authorization-spear_exp.sol.
//
// Run offline: forge test --offline -vv
contract CompactEmissarySlotPatchTest is Test {
    /// Same attack, patched Compact: assignEmissary writes only the caller's slot,
    /// so getEmissary(victim) is not the attacker and run() reverts on "shared slot".
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        TheCompact compact = exploit.compact();
        MockERC20 token = exploit.token();
        Victim victim = exploit.victim();
        AttackerRecv recv = exploit.attackerRecv();
        bytes12 tag = exploit.LOCK_TAG();

        assertEq(compact.locked(address(victim), tag), 100 ether, "setup: victim locked");
        assertEq(token.balanceOf(address(compact)), 100 ether, "setup: compact holds LOCK");

        vm.expectRevert(bytes("shared slot"));
        exploit.run();

        assertEq(compact.locked(address(victim), tag), 100 ether, "victim lock intact");
        assertEq(token.balanceOf(address(recv)), 0, "attacker receiver got nothing");
        assertEq(token.balanceOf(address(compact)), 100 ether, "compact still holds LOCK");
        assertEq(compact.getEmissary(address(victim), tag), address(0), "victim emissary unset");
        assertEq(exploit.stolen(), 0, "no stolen amount recorded");
    }

    /// Honest sponsors keep isolated emissaries, and an assigned emissary can still claim.
    function test_patched_emissaryIsolatedAndClaimWorks() public {
        MockERC20 token = new MockERC20("LOCK");
        TheCompact compact = new TheCompact(token);
        bytes12 tag = bytes12(uint96(0xffffffffffffffffffffffff));

        address sponsorA = address(0xA11);
        address sponsorB = address(0xB22);

        token.mint(sponsorA, 100 ether);
        vm.startPrank(sponsorA);
        token.approve(address(compact), 100 ether);
        compact.deposit(tag, 100 ether);
        compact.assignEmissary(tag, address(this));
        vm.stopPrank();

        assertEq(compact.getEmissary(sponsorA, tag), address(this), "A assigned this");
        assertEq(compact.getEmissary(sponsorB, tag), address(0), "B still unset");

        vm.prank(sponsorB);
        compact.assignEmissary(tag, address(0xE2));
        assertEq(compact.getEmissary(sponsorA, tag), address(this), "A unchanged after B assign");
        assertEq(compact.getEmissary(sponsorB, tag), address(0xE2), "B has its own emissary");

        compact.claimAsEmissary(sponsorA, tag, address(this), 40 ether);
        assertEq(token.balanceOf(address(this)), 40 ether, "emissary received claim");
        assertEq(compact.locked(sponsorA, tag), 60 ether, "A lock reduced by claim");
        assertEq(token.balanceOf(address(compact)), 60 ether, "compact retains remainder");
    }
}
