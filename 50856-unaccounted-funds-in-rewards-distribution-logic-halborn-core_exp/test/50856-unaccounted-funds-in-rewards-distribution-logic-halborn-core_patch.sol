// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Rewards.receiveRewards
// subtracts the member share from remain only after a successful send, the change
// CoreDAO shipped in SystemReward.sol at commit 340eca9. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/50856-unaccounted-funds-in-rewards-distribution-logic-halborn-core.sol";

// Patch verification for finding 50856 (failed reward send still consumes remain).
// The control (the failed send leaves 100 unaccounted on the original code) is the
// PoC's own test, test/50856-unaccounted-funds-in-rewards-distribution-logic-halborn-core_exp.sol.
//
// Run offline: forge test --offline -vv
contract Acceptor {
    receive() external payable {}
}

contract Finding50856PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched Rewards: the failed send leaves remain at 100, so the
    /// exploit's check that remain is already 0 reverts and nothing is marked stuck.
    function test_patched_exploitBlocked() public {
        vm.deal(address(this), 100 ether);
        Exploit e = new Exploit();

        vm.expectRevert(bytes("remain already spent"));
        e.run{value: 100 ether}();

        // The run was rolled back: no STUCK-REWARD marked.
        assertEq(address(e.rewards()), address(0), "rewards not stored");
        assertEq(address(e.marker()), address(0), "marker not stored");

        // The same failed-send state the exploit builds now keeps remain in step
        // with the balance: 100 is still in the contract and still in remain.
        Rejector rejector = new Rejector();
        Rewards rewards = new Rewards(address(rejector));
        rewards.receiveRewards{value: 100 ether}();
        assertTrue(rewards.failed(), "send failed");
        assertEq(rewards.remain(), 100 ether, "remain still holds the failed share");
        assertEq(address(rewards).balance, 100 ether, "100 still in the contract");
        assertEq(rewards.delivered(), 0, "nothing delivered");
        console2.log("patched remain after failed send");
        console2.log(rewards.remain());
        console2.log("patched balance after failed send");
        console2.log(address(rewards).balance);
    }

    /// Honest use of the patched receiveRewards: a member that accepts ETH is paid
    /// the share and remain goes to 0; a member that rejects leaves remain at 100.
    function test_patched_successfulSendStillPaysMember() public {
        Acceptor member = new Acceptor();
        Rewards rewards = new Rewards(address(member));
        rewards.receiveRewards{value: 100 ether}();

        assertFalse(rewards.failed(), "send succeeded");
        assertEq(rewards.delivered(), 100 ether, "member paid");
        assertEq(address(member).balance, 100 ether, "member holds 100");
        assertEq(rewards.remain(), 0, "remain cleared after success");
        assertEq(address(rewards).balance, 0, "contract emptied");
        assertEq(rewards.recorded(), 100 ether, "deposit recorded");
    }
}
