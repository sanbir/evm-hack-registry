// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BaseMilestone.onlyDeposited
// adds totalWithdrawnAmount to the live balance before comparing it with
// allocation * recipients.length, so tokens already paid out still count as deposited.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/47910-locked-tokens-in-milestone-contract-ottersec-none-vtvl-pdf.sol";

// Patch verification for finding 47910 (VTVL BaseMilestone: onlyDeposited locks the remainder).
// The control (Bob's 100 is locked on the original code) is the PoC's own test,
// test/47910-locked-tokens-in-milestone-contract-ottersec-none-vtvl-pdf_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding47910PatchTest is Test {
    uint256 internal constant ALLOCATION = 100 ether;

    /// Same run, patched milestone: Bob's setComplete now succeeds, so the exploit's check
    /// that Bob was locked out fails and the run is rolled back. Replaying the same steps
    /// shows Bob completes and withdraws his 100 with no top-up.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        BaseMilestone milestone = e.milestone();
        address alice = address(e.alice());
        address bob = address(e.bob());

        vm.expectRevert(bytes("bob was not locked"));
        e.run();

        // The run was rolled back: nothing minted, deposited or paid.
        assertEq(token.balanceOf(address(milestone)), 0, "rolled back");
        assertFalse(milestone.isComplete(bob), "bob not complete after rollback");

        // The same sequence the exploit performs, against the patched milestone.
        token.mint(address(this), 2 * ALLOCATION);
        token.transfer(address(milestone), 2 * ALLOCATION);
        milestone.setComplete(alice);
        milestone.withdraw(alice);
        assertEq(token.balanceOf(address(milestone)), ALLOCATION, "100 left after alice");

        // Vulnerable code reverted NOT_DEPOSITED here (100 < 200). Patched: 100 + 100 >= 200.
        milestone.setComplete(bob);
        milestone.withdraw(bob);

        assertTrue(milestone.isComplete(bob), "bob completed");
        assertEq(token.balanceOf(bob), ALLOCATION, "bob received 100");
        assertEq(token.balanceOf(alice), ALLOCATION, "alice keeps 100");
        assertEq(token.balanceOf(address(milestone)), 0, "nothing stuck");
        assertEq(milestone.totalWithdrawnAmount(), 2 * ALLOCATION, "both allocations paid");
        console2.log("bob received", token.balanceOf(bob));
        console2.log("left in milestone", token.balanceOf(address(milestone)));
    }

    /// The guard still does its job: a milestone that is not fully funded cannot be
    /// completed, before or after a withdrawal.
    function test_patched_underfundedMilestoneStillRejected() public {
        (MockToken token, BaseMilestone milestone, address alice, address bob) = _deploy();

        // 150 deposited for two recipients of 100: not fully deposited.
        token.mint(address(this), 150 ether);
        token.transfer(address(milestone), 150 ether);
        vm.expectRevert(bytes("NOT_DEPOSITED"));
        milestone.setComplete(alice);

        // Top up to exactly 200: Alice can complete and withdraw.
        token.mint(address(this), 50 ether);
        token.transfer(address(milestone), 50 ether);
        milestone.setComplete(alice);
        milestone.withdraw(alice);

        // Tokens drained by other means are not covered by withdrawals: if the remaining
        // 100 drops to 99, Bob's allocation is no longer fully deposited.
        vm.prank(address(milestone));
        token.transfer(address(0xdead), 1);
        vm.expectRevert(bytes("NOT_DEPOSITED"));
        milestone.setComplete(bob);
        assertFalse(milestone.isComplete(bob), "bob not complete while underfunded");
    }

    /// Honest flow in the other order: Bob first, then Alice, each paid exactly once.
    function test_patched_bothRecipientsPaidInAnyOrder() public {
        (MockToken token, BaseMilestone milestone, address alice, address bob) = _deploy();
        token.mint(address(this), 200 ether);
        token.transfer(address(milestone), 200 ether);

        milestone.setComplete(bob);
        milestone.withdraw(bob);
        milestone.setComplete(alice);
        milestone.withdraw(alice);

        assertEq(token.balanceOf(alice), ALLOCATION, "alice 100");
        assertEq(token.balanceOf(bob), ALLOCATION, "bob 100");
        assertEq(token.balanceOf(address(milestone)), 0, "fully released");

        vm.expectRevert(BaseMilestone.AlreadyWithdrawn.selector);
        milestone.withdraw(alice);
        vm.expectRevert(BaseMilestone.AlreadyCompleted.selector);
        milestone.setComplete(bob);
    }

    function _deploy() internal returns (MockToken token, BaseMilestone milestone, address alice, address bob) {
        token = new MockToken("VTVL", "VTVL", 18);
        alice = address(new Recipient());
        bob = address(new Recipient());
        address[] memory who = new address[](2);
        who[0] = alice;
        who[1] = bob;
        milestone = new BaseMilestone(token, ALLOCATION, who);
    }
}
