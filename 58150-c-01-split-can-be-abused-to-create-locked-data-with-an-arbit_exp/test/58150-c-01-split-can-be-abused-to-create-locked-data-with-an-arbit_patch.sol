// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingEscrow.split() requires
// 0 < _splitAmount <= the locked amount before the subtraction, the check Pashov's C-01
// recommends. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/58150-c-01-split-can-be-abused-to-create-locked-data-with-an-arbit.sol";

// Patch verification for finding 58150 (KittenSwap VotingEscrow.split, arbitrary amount).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58150-c-01-split-can-be-abused-to-create-locked-data-with-an-arbit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58150PatchTest is Test {
    /// Same attack, patched escrow: split(id, 10_000 ether) on a 100 ether lock reverts, so
    /// no inflated lock exists, no yes vote is cast and no BRIBE is paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token lockToken = e.lockToken();
        Token bribe = e.bribe();
        VotingEscrow ve = e.ve();
        Governor gov = e.gov();

        vm.expectRevert(bytes("amount"));
        e.run();

        // The whole run is rolled back: no BRIBE left the governor and no votes were cast.
        assertEq(bribe.balanceOf(address(this)), 0, "attacker got no BRIBE");
        assertEq(bribe.balanceOf(address(gov)), 10_000 ether, "governor keeps its 10000 BRIBE");
        assertEq(gov.yesVotes(), 0, "no yes votes");
        assertEq(gov.noVotes(), 0, "no votes at all");
        assertEq(ve.nextId(), 1, "no lock was ever minted");
        assertEq(lockToken.balanceOf(address(ve)), 0, "nothing locked");
        assertEq(lockToken.balanceOf(address(e)), 100 ether, "attacker keeps its 100 LOCK");
    }

    /// The other half of the check: an _amount whose int128 cast is negative (here
    /// 2^128 - 1 -> -1) would make the first child value + 1. It is rejected too.
    function test_patched_negativeCastSplitRejected() public {
        Token lock = new Token("Lock", "LOCK");
        VotingEscrow ve = new VotingEscrow(lock);
        lock.mint(address(this), 100 ether);
        lock.approve(address(ve), type(uint256).max);
        uint256 id = ve.create_lock(100 ether);

        vm.expectRevert(bytes("amount"));
        ve.split(id, type(uint128).max);

        (int128 still, ) = ve.locked(id);
        assertEq(still, int128(uint128(100 ether)), "original lock unchanged");
        assertEq(ve.ownerOf(id), address(this), "still owned");
    }

    /// Honest splits still work: a 40/60 split conserves the lock, the children carry the
    /// right voting power, and a full-amount split is allowed (one child is 0).
    function test_patched_fairSplitStillWorks() public {
        Token lock = new Token("Lock", "LOCK");
        VotingEscrow ve = new VotingEscrow(lock);
        lock.mint(address(this), 100 ether);
        lock.approve(address(ve), type(uint256).max);
        uint256 id = ve.create_lock(100 ether);

        (uint256 a, uint256 b) = ve.split(id, 40 ether);
        (int128 left, ) = ve.locked(a);
        (int128 right, ) = ve.locked(b);
        assertEq(left, int128(uint128(60 ether)), "remainder leg");
        assertEq(right, int128(uint128(40 ether)), "requested leg");
        assertEq(ve.votingPower(a) + ve.votingPower(b), 100 ether, "children sum to the parent");
        assertEq(ve.ownerOf(id), address(0), "parent burned");
        assertEq(ve.ownerOf(a), address(this), "child 1 owned");
        assertEq(ve.ownerOf(b), address(this), "child 2 owned");

        (uint256 c, uint256 d) = ve.split(a, 60 ether);
        assertEq(ve.votingPower(c), 0, "full split: empty leg");
        assertEq(ve.votingPower(d), 60 ether, "full split: whole lock moves");
        assertEq(lock.balanceOf(address(ve)), 100 ether, "escrow still holds the 100 deposited");
    }
}
