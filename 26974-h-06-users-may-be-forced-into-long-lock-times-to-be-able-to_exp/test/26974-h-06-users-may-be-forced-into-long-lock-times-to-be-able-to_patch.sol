// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): delegate() and
// _delegate() are deleted, the fix veRWA shipped in canto-verwa-protocol PR #5.
// Bob still sends delegate(address) through IVotingEscrowV1, because the
// patched VotingEscrow no longer declares that function.
import "../patch/src/test/26974-h-06-users-may-be-forced-into-long-lock-times-to-be-able-to.sol";

// Patch verification for finding 26974 (H-06): undelegating back to yourself
// could force a lock extension of up to 5 years.
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/26974-h-06-users-may-be-forced-into-long-lock-times-to-be-able-to_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract VotingEscrowDelegateLockTimePatchTest is Test {
    // Same slot as the original test. pointHistory is a fixed Point[1e18] at
    // slot 4 and Point occupies 3 slots, so `locked` is at 3e18+7.
    uint256 internal constant LOCKED_BASE_SLOT = 3_000_000_000_000_000_007;

    function _lockedEndSlot(address user) internal pure returns (bytes32) {
        bytes32 base = keccak256(abi.encode(user, LOCKED_BASE_SLOT));
        return bytes32(uint256(base) + 1); // LockedBalance.end is field #1
    }

    /// Same attack, patched escrow: delegate(dave) hits no function and reverts,
    /// so Bob's voting power never moves and his unlock time is not extended.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e), 2 ether);
        e.seed();

        uint256 bobEnd = e.ve().lockEnd(address(e.bob()));
        uint256 daveEnd = e.ve().lockEnd(address(e.dave()));
        vm.store(address(e.ve()), _lockedEndSlot(address(e.dave())), bytes32(daveEnd + 7 days));
        emit log_named_uint("bob lock end", bobEnd);
        emit log_named_uint("dave lock end", e.ve().lockEnd(address(e.dave())));

        vm.expectRevert(bytes(""));
        e.run();

        (,,, address bobDelegatee) = e.ve().locked(address(e.bob()));
        (,, int128 daveDelegated,) = e.ve().locked(address(e.dave()));
        assertEq(bobDelegatee, address(e.bob()), "bob stays self-delegated");
        assertEq(e.ve().lockEnd(address(e.bob())), bobEnd, "bob's lock was not extended");
        assertEq(uint256(uint128(daveDelegated)), 1 ether, "dave does not hold bob's voting power");
        emit log_named_uint("dave delegated", uint256(uint128(daveDelegated)));
    }

    /// Honest locks still self-delegate, keep their own unlock time, and pay
    /// out at that time. The removed selector cannot move power or extend a lock.
    function test_patched_lockAndWithdrawStillWork() public {
        VotingEscrow ve = new VotingEscrow("veCANTO", "veCANTO");
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(alice, 1 ether);
        vm.deal(bob, 1 ether);

        vm.prank(alice);
        ve.createLock{value: 1 ether}(1 ether);
        uint256 aliceEnd = ve.lockEnd(alice);
        (int128 aliceAmount,, int128 aliceDelegated, address aliceDelegatee) = ve.locked(alice);
        assertEq(uint256(uint128(aliceAmount)), 1 ether, "alice locked 1 ether");
        assertEq(uint256(uint128(aliceDelegated)), 1 ether, "alice's power stays on her lock");
        assertEq(aliceDelegatee, alice, "createLock self-delegates");
        assertGt(ve.balanceOf(alice), 0, "self-delegated lock has voting power");

        vm.warp(block.timestamp + 8 days);
        vm.prank(bob);
        ve.createLock{value: 1 ether}(1 ether);
        uint256 bobEnd = ve.lockEnd(bob);
        assertGt(bobEnd, aliceEnd, "a later lock unlocks later");
        assertEq(ve.lockEnd(alice), aliceEnd, "alice's unlock did not move");

        vm.prank(alice);
        (bool ok,) = address(ve).call(abi.encodeWithSignature("delegate(address)", bob));
        assertFalse(ok, "delegate is not an external function");
        (,,, aliceDelegatee) = ve.locked(alice);
        assertEq(aliceDelegatee, alice, "alice stays self-delegated");
        assertEq(ve.lockEnd(alice), aliceEnd, "calling the old selector did not extend alice");

        vm.warp(aliceEnd);
        uint256 before = alice.balance;
        vm.prank(alice);
        ve.withdraw();
        assertEq(alice.balance - before, 1 ether, "alice withdraws her 1 ether at the original unlock");
        (aliceAmount,,,) = ve.locked(alice);
        assertEq(aliceAmount, 0, "alice's lock is cleared");

        assertEq(ve.lockEnd(bob), bobEnd, "bob's unlock is unchanged");
        vm.warp(bobEnd);
        before = bob.balance;
        vm.prank(bob);
        ve.withdraw();
        assertEq(bob.balance - before, 1 ether, "bob withdraws his 1 ether at his own unlock");
        emit log_named_uint("alice withdrawn", 1 ether);
        emit log_named_uint("bob withdrawn", 1 ether);
    }
}
