// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PoolGovernance.proposeEpoch
// removes the previous vote before incrementing voteCounter, the reorder Smoothly
// shipped for Pashov C-01 in commit 028ba5e. Everything else is the vulnerable file,
// including PoolGovernanceFixed and the Exploit.
import "../patch/src/test/26460-c-01-operators-can-cast-an-extra-vote-to-get-voting-majority.sol";

// Patch verification for finding 26460 (a repeat vote is counted before the old one
// is removed). The control (the attack succeeds on the original code) is the PoC's
// own test, test/26460-c-01-operators-can-cast-an-extra-vote-to-get-voting-majority_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding26460PatchTest is Test {
    bytes32 internal constant CHOICE = keccak256("epoch");
    bytes32 internal constant OTHER = keccak256("other");

    /// Same attack, patched governance: the second vote counts as 1, so the exploit's
    /// require(lastCount == 2) reverts and the 1000 POOL stays in the treasury.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        PoolGovernance gov = e.gov();
        address sink = e.sink();

        vm.expectRevert(bytes("one higher than the stake"));
        e.run();

        assertEq(token.balanceOf(sink), 0, "sink empty");
        assertEq(token.balanceOf(address(gov)), 1_000 ether, "treasury kept");
        assertFalse(gov.executed(), "not executed");
        assertEq(gov.lastCount(), 0, "rolled back");
        assertEq(gov.voteCounter(0, CHOICE), 0, "no vote stored");
        console2.log("patched sink");
        console2.log(token.balanceOf(sink));
        console2.log("patched treasury");
        console2.log(token.balanceOf(address(gov)));
    }

    /// A repeat stays at 1. Switching choices clears the old counter. Two of three
    /// distinct votes still reach 66 percent and pay 1000 once.
    function test_patched_repeatCountsOnceAndMajorityPays() public {
        MockToken token = new MockToken();
        Receiver sink = new Receiver();
        PoolGovernance gov = new PoolGovernance(address(token), address(sink));
        token.mint(address(gov), 1_000 ether);
        address op2 = address(0xB0B);
        gov.addOperator(address(this));
        gov.addOperator(op2);
        gov.addOperator(address(0xC0C));

        gov.proposeEpoch(CHOICE);
        assertEq(gov.lastCount(), 1, "first count");
        assertEq(gov.voteCounter(0, CHOICE), 1, "first counter");
        assertFalse(gov.executed(), "first vote does not pass");
        assertEq(token.balanceOf(address(sink)), 0, "nothing paid yet");

        gov.proposeEpoch(CHOICE);
        assertEq(gov.lastCount(), 1, "repeat counts once");
        assertEq(gov.voteCounter(0, CHOICE), 1, "repeat counter");
        assertFalse(gov.executed(), "repeat does not pass");
        assertEq(token.balanceOf(address(gov)), 1_000 ether, "treasury still full");

        gov.proposeEpoch(OTHER);
        assertEq(gov.voteCounter(0, CHOICE), 0, "old choice removed");
        assertEq(gov.voteCounter(0, OTHER), 1, "new choice counted once");
        assertEq(gov.lastCount(), 1, "switch counts as 1");
        assertFalse(gov.executed(), "switch does not pass");

        vm.prank(op2);
        gov.proposeEpoch(CHOICE);
        assertEq(gov.voteCounter(0, CHOICE), 1, "abandoned choice is only op2");
        assertEq(gov.lastCount(), 1, "one vote does not pass");
        assertFalse(gov.executed(), "ghost vote is gone");
        assertEq(token.balanceOf(address(sink)), 0, "still unpaid");

        vm.prank(op2);
        gov.proposeEpoch(OTHER);
        assertEq(gov.lastCount(), 2, "two of three");
        assertEq(gov.voteCounter(0, OTHER), 2, "both current votes");
        assertEq(gov.voteCounter(0, CHOICE), 0, "abandoned choice cleared");
        assertTrue(gov.executed(), "66 percent passes");
        assertEq(token.balanceOf(address(sink)), 1_000 ether, "1000 paid once");
        assertEq(token.balanceOf(address(gov)), 0, "treasury emptied once");
        console2.log("honest lastCount");
        console2.log(gov.lastCount());
        console2.log("honest sink");
        console2.log(token.balanceOf(address(sink)));
    }
}
