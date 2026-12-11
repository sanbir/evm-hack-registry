// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): proposeBlock passes the
// proposer (msg.sender) to the hook as meta.sender, and AssignmentHook pulls the ERC20
// prover fee from that sender instead of meta.coinbase, the fix Taiko shipped in
// taiko-mono PR #16327. Everything else is the vulnerable file, including the Exploit.
import "../patch/src/test/31932-h-04-taiko-l1-proposer-can-maliciously-cause-loss-of-funds-b.sol";

// Patch verification for finding 31932 (Taiko C4 2024-03 H-04).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/31932-h-04-taiko-l1-proposer-can-maliciously-cause-loss-of-funds-b_exp.sol (test_attack).
//
// Run: forge test --offline -vv
contract TaikoCoinbaseFeePatchTest is Test {
    /// Same attack, patched code: B still names A as coinbase, but the fee is pulled from
    /// B (the Exploit, which holds no TKO and has no allowance), so transferFrom underflows
    /// and the proposal reverts. A keeps its 100 TKO and its 100 TKO allowance.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeToken token = e.token();
        address victim = address(e.victim());
        address hook = address(e.hook());
        assertEq(token.balanceOf(victim), 100 ether, "setup: A holds 100 TKO");
        assertEq(token.allowance(victim, hook), 100 ether, "setup: A approved the hook");

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        assertEq(token.balanceOf(victim), 100 ether, "A keeps 100 TKO");
        assertEq(token.allowance(victim, hook), 100 ether, "A's allowance is untouched");
        assertEq(token.balanceOf(address(e)), 0, "B's prover got nothing");
        assertEq(e.victimLost(), 0, "no loss recorded");
        assertEq(e.proverGained(), 0, "no gain recorded");
    }

    /// An honest proposer can still set a custom L2 coinbase (here A) and pays the prover
    /// fee itself. A's approved balance is not touched.
    function test_patched_proposerPaysFeeWithCustomCoinbase() public {
        FeeToken token = new FeeToken();
        AssignmentHook hook = new AssignmentHook(token);
        TaikoPropose taiko = new TaikoPropose(hook);
        address proposer = makeAddr("proposer");
        address coinbase = makeAddr("A");
        address prover = makeAddr("prover");

        token.mint(proposer, 100 ether);
        token.mint(coinbase, 100 ether);
        vm.prank(proposer);
        token.approve(address(hook), 100 ether);
        vm.prank(coinbase);
        token.approve(address(hook), 100 ether);

        vm.prank(proposer);
        taiko.proposeBlock(coinbase, prover, 40 ether);

        assertEq(taiko.chosenCoinbase(), coinbase, "custom coinbase kept");
        assertEq(hook.lastCoinbase(), coinbase, "hook sees the custom coinbase");
        assertEq(token.balanceOf(prover), 40 ether, "prover paid 40 TKO");
        assertEq(token.balanceOf(proposer), 60 ether, "proposer paid the fee");
        assertEq(token.balanceOf(coinbase), 100 ether, "coinbase not charged");
        assertEq(token.allowance(coinbase, address(hook)), 100 ether, "coinbase allowance untouched");

        // Zero coinbase still defaults to the proposer, who pays again.
        vm.prank(proposer);
        taiko.proposeBlock(address(0), prover, 40 ether);
        assertEq(taiko.chosenCoinbase(), proposer, "zero coinbase defaults to proposer");
        assertEq(token.balanceOf(prover), 80 ether, "prover paid twice");
        assertEq(token.balanceOf(proposer), 20 ether, "proposer paid both fees");
    }

    /// The PoC's own control flow (coinbase zero, the proposer pays) still works on the
    /// patched code.
    function test_patched_controlFlowStillWorks() public {
        Exploit e = new Exploit();
        e.runControl();
        assertEq(e.token().balanceOf(address(e.victim())), 100 ether, "A untouched");
        assertEq(e.token().balanceOf(address(e)), 40 ether, "proposer paid itself as prover");
    }
}
