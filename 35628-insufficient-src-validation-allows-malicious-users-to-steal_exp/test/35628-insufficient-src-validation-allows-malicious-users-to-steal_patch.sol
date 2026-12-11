// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): WSHIDO.transferFrom checks
// the allowance the way WETH9 does (skip only for an infinite approval, otherwise
// require allowance >= wad). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/35628-insufficient-src-validation-allows-malicious-users-to-steal.sol";

// Patch verification for finding 35628 (WSHIDO transferFrom moves tokens on a zero allowance).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35628-insufficient-src-validation-allows-malicious-users-to-steal_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35628PatchTest is Test {
    address constant VICTIM = 0x3333333333333333333333333333333333333333;

    /// Same attack, patched token: transferFrom reverts with "allowance" on the zero
    /// allowance, so run() is rolled back and nothing reaches the attacker.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        WSHIDO token = e.token();

        vm.expectRevert(bytes("allowance"));
        e.run();
        assertEq(token.balanceOf(address(e)), 0, "attacker received nothing");
        assertEq(e.taken(), 0, "no stolen amount recorded");

        // The same call against a victim who already holds 1,000 WSHIDO (and never
        // approved the attacker): the victim keeps every token.
        vm.prank(address(e));
        token.mint(VICTIM, 1000 ether);
        assertEq(token.allowance(VICTIM, address(e)), 0, "victim never approved");

        vm.expectRevert(bytes("allowance"));
        e.run();
        assertEq(token.balanceOf(VICTIM), 1000 ether, "victim keeps 1000 WSHIDO");
        assertEq(token.balanceOf(address(e)), 0, "attacker still has nothing");
    }

    /// Honest flow: an approved spender pulls exactly its allowance, the allowance is
    /// spent, and one more wei over the allowance reverts.
    function test_patched_approvedTransferFromWorks() public {
        WSHIDO token = new WSHIDO();
        address owner_ = address(0xA11CE);
        address spender = address(0xB0B);
        token.mint(owner_, 1000 ether);

        vm.prank(owner_);
        token.approve(spender, 400 ether);

        vm.prank(spender);
        assertTrue(token.transferFrom(owner_, spender, 400 ether));
        assertEq(token.balanceOf(owner_), 600 ether, "owner debited 400");
        assertEq(token.balanceOf(spender), 400 ether, "spender credited 400");
        assertEq(token.allowance(owner_, spender), 0, "allowance spent");

        vm.prank(spender);
        vm.expectRevert(bytes("allowance"));
        token.transferFrom(owner_, spender, 1);
        assertEq(token.balanceOf(owner_), 600 ether, "owner keeps 600");
    }

    /// WETH9 semantics kept: an infinite approval is not decremented, and a holder can
    /// move its own tokens through transferFrom without any approval.
    function test_patched_infiniteApprovalAndSelfTransferWork() public {
        WSHIDO token = new WSHIDO();
        address owner_ = address(0xA11CE);
        address spender = address(0xB0B);
        token.mint(owner_, 1000 ether);

        vm.prank(owner_);
        token.approve(spender, type(uint256).max);
        vm.prank(spender);
        token.transferFrom(owner_, spender, 300 ether);
        assertEq(token.allowance(owner_, spender), type(uint256).max, "infinite approval untouched");
        assertEq(token.balanceOf(spender), 300 ether, "spender credited 300");

        vm.prank(owner_);
        token.transferFrom(owner_, address(0xCAFE), 200 ether);
        assertEq(token.balanceOf(owner_), 500 ether, "owner moved its own 200");
        assertEq(token.balanceOf(address(0xCAFE)), 200 ether, "recipient credited 200");
    }
}
