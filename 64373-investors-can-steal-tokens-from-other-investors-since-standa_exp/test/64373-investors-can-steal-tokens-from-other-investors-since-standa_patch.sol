// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StandardToken.transferFrom
// requires `_value <= allowance[_from][msg.sender]` and decrements the allowance before
// moving the balance, the fix Securitize shipped in dstoken commit aefb895. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/64373-investors-can-steal-tokens-from-other-investors-since-standa.sol";

// Patch verification for finding 64373 (StandardToken.transferFrom never checks approvals).
// The control (the theft succeeds on the original code) is the PoC's own test,
// test/64373-investors-can-steal-tokens-from-other-investors-since-standa_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding64373PatchTest is Test {
    address internal constant VICTIM = address(0xBEEF);

    /// Same attack, patched token: the unapproved transferFrom reverts, so the whole run
    /// (issue + theft) is rolled back and no tokens reach the attacker.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        StandardToken token = exploit.dsToken();

        vm.expectRevert(bytes("Not enough allowance"));
        exploit.run();

        assertEq(token.balanceOf(address(exploit)), 0, "attacker got nothing");
        assertEq(token.allowance(VICTIM, address(exploit)), 0, "victim never approved");

        // Same state the exploit builds, without the revert unwinding it: the victim
        // holds 500 and the attacker's direct transferFrom still cannot touch it.
        token.issueTokens(VICTIM, 500);
        vm.prank(address(exploit));
        vm.expectRevert(bytes("Not enough allowance"));
        token.transferFrom(VICTIM, address(exploit), 100);
        assertEq(token.balanceOf(VICTIM), 500, "victim keeps 500");
        assertEq(token.balanceOf(address(exploit)), 0, "attacker still 0");
        console2.log("victim balance after blocked theft", token.balanceOf(VICTIM));
    }

    /// An approved spender can still transferFrom, the allowance is consumed, and
    /// spending beyond it reverts.
    function test_patched_approvedTransferFromStillWorks() public {
        StandardToken token = new StandardToken();
        address owner = address(0xA11CE);
        address spender = address(0xB0B);
        address to = address(0xCAFE);
        token.issueTokens(owner, 500);

        vm.prank(owner);
        assertTrue(token.approve(spender, 150), "approve");

        vm.prank(spender);
        assertTrue(token.transferFrom(owner, to, 100), "transferFrom");
        assertEq(token.balanceOf(owner), 400, "owner debited");
        assertEq(token.balanceOf(to), 100, "recipient credited");
        assertEq(token.allowance(owner, spender), 50, "allowance consumed");

        vm.prank(spender);
        vm.expectRevert(bytes("Not enough allowance"));
        token.transferFrom(owner, to, 51);

        vm.prank(spender);
        token.transferFrom(owner, to, 50);
        assertEq(token.allowance(owner, spender), 0, "allowance used up");
        assertEq(token.balanceOf(to), 150, "recipient got the full approved 150");
        assertEq(token.balanceOf(owner), 350, "owner keeps the rest");
    }
}
