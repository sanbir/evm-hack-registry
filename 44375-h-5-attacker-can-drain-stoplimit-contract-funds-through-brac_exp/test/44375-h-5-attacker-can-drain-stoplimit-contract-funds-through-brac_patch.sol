// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StopLimit no longer leaves
// Bracket a standing type(uint256).max allowance on its input token. In Oku's fix
// (gfx-labs/oku-custom-order-types PR #1) performUpkeep resets the allowance to 0,
// approves exactly order.amountIn for the fill and resets it to 0 again afterwards, so
// between upkeeps Bracket can pull nothing. Everything else is byte-for-byte the
// vulnerable file apart from one comment, including the Exploit and the attack it runs.
import "../patch/src/test/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac.sol";

// Patch verification for finding 44375 (StopLimit gives Bracket an unlimited allowance).
// The control (the drain succeeds on the original code) is the PoC's own test,
// test/44375-h-5-attacker-can-drain-stoplimit-contract-funds-through-brac_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44375PatchTest is Test {
    /// Same attack, patched StopLimit: Bracket has no allowance left to spend, so the
    /// transferFrom it is used to make reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        // Same deployment the exploit builds, to read the state the patched code leaves.
        Token t = new Token();
        Bracket b = new Bracket(t);
        StopLimit s = new StopLimit(t, address(b));
        assertEq(t.balanceOf(address(s)), 1000, "StopLimit holds the pooled funds");
        assertEq(t.allowance(address(s), address(b)), 0, "no standing allowance for Bracket");

        // The attacker's pull through Bracket now fails: Token.transferFrom's require(a>=n)
        // reverts with empty data.
        vm.expectRevert(bytes(""));
        b.drain(s, 1000);
        assertEq(t.balanceOf(address(s)), 1000, "StopLimit keeps all 1000");
        assertEq(t.balanceOf(address(this)), 0, "attacker got nothing");

        // The PoC's own run: same calls, rolled back by the same revert.
        vm.expectRevert(bytes(""));
        e.run();
        assertFalse(e.harmed(), "no harm recorded");
        console2.log("StopLimit balance after blocked drain", t.balanceOf(address(s)));
    }

    /// StopLimit still works with the exact-amount hand-off Oku shipped: for one order,
    /// StopLimit approves exactly amountIn, Bracket pulls exactly that, the allowance is
    /// reset to 0 and the other users' funds cannot be pulled afterwards.
    function test_patched_exactOrderHandoffStillWorks() public {
        Token t = new Token();
        Bracket b = new Bracket(t);
        StopLimit s = new StopLimit(t, address(b));
        assertEq(address(s.token()), address(t), "token set");
        assertEq(t.balanceOf(address(s)), 1000, "funds held");
        assertEq(t.allowance(address(s), address(b)), 0, "starts at 0");

        // performUpkeep for an order of 250: approve exactly order.amountIn.
        vm.prank(address(s));
        t.approve(address(b), 250);
        // The fill moves exactly the order's amount.
        b.drain(s, 250);
        assertEq(t.balanceOf(address(this)), 250, "order amount handed off");
        assertEq(t.balanceOf(address(s)), 750, "other orders' funds stay");
        assertEq(t.allowance(address(s), address(b)), 0, "allowance fully spent");

        // ...and the allowance is reset to 0 after the fill (a no-op here, as in Oku's fix).
        vm.prank(address(s));
        t.approve(address(b), 0);

        // Nothing more can be pulled for the remaining 750.
        vm.expectRevert(bytes(""));
        b.drain(s, 1);
        assertEq(t.balanceOf(address(s)), 750, "remaining funds safe");
    }
}
