// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): each request stores
// cumulativeWithdrawn, then that cursor grows by the request size, matching
// Valantis's cumulativeAmountToken1LPWithdrawal checkpoint. Everything else is
// byte-for-byte the vulnerable file, including QueueFixed.
import "../patch/src/test/56685-vlts3-9-withdrawal-queue-priority-bypass-for-feeless-instant.sol";

// Patch verification for finding 56685 (later LP claim spends an earlier fill).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56685-vlts3-9-withdrawal-queue-priority-bypass-for-feeless-instant_exp.sol.
//
// Run offline: cd 56685-vlts3-9-withdrawal-queue-priority-bypass-for-feeless-instant_exp && forge test --offline -vv
contract Finding56685PatchTest is Test {
    address internal constant FIRST = 0x3333333333333333333333333333333333333333;
    address internal constant LATER = 0x2222222222222222222222222222222222222222;

    /// Same attack, patched Exploit: the later claim needs 11, the fill is 10,
    /// so run() reverts and nobody is paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e), 10 ether);

        vm.expectRevert(bytes("cannotYetClaim"));
        e.run();

        assertEq(LATER.balance, 0, "later received nothing");
        assertEq(FIRST.balance, 0, "first received nothing");
        assertEq(address(e).balance, 10 ether, "fill stays in the module");
        assertEq(e.paidToLater(), 0, "later was not paid");
        assertFalse(e.laterReady(), "later claim did not complete");
    }

    /// After the same 10 HYPE fill, the first LP can claim 10 and the later LP waits.
    function test_patched_firstLpPaidAfterFill() public {
        Exploit e = new Exploit();
        vm.deal(address(e), 10 ether);
        e.open(FIRST, 10 ether);
        e.open(LATER, 1 ether);
        e.update();

        assertEq(e.cumulativeWithdrawn(), 11 ether, "requested cursor");
        assertEq(e.cumulativeClaimable(), 10 ether, "claimable cursor");

        vm.expectRevert(bytes("cannotYetClaim"));
        e.claim(1);

        e.claim(0);
        assertEq(FIRST.balance, 10 ether, "first received 10");
        assertEq(LATER.balance, 0, "later still waiting");
        assertEq(address(e).balance, 0, "fill consumed by the first LP");
        assertEq(e.claimable(), 0, "claimable emptied");
    }

    /// Once 11 HYPE is claimable, the later LP can take 1 after the first LP takes 10.
    function test_patched_laterLpPaidAfterFullQueueFill() public {
        Exploit e = new Exploit();
        vm.deal(address(e), 11 ether);
        e.open(FIRST, 10 ether);
        e.open(LATER, 1 ether);
        e.update();

        e.claim(0);
        e.claim(1);
        assertEq(FIRST.balance, 10 ether, "first received 10");
        assertEq(LATER.balance, 1 ether, "later received 1");
        assertEq(address(e).balance, 0, "both claims paid");
    }
}
