// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VePeg.delegate now requires
// the caller to own the lock it delegates, the check Pashov's C-01 recommends
// (_isApprovedOrOwner; this reduction has no approvals, so it is the owner check).
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import {Exploit, Reward, VePeg} from
    "../patch/src/test/57821-c-01-delegate-permits-unauthorized-vote-delegation-pashov-au.sol";

// Patch verification for finding 57821 (Hyperstable vePeg C-01, unauthorized delegate).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57821-c-01-delegate-permits-unauthorized-vote-delegation-pashov-au_exp.sol.
//
// Run offline: forge test --offline -vv
contract DelegatePatchTest is Test {
    address constant VICTIM = address(uint160(uint256(keccak256("victim"))));

    /// Same attack, patched VePeg: delegate(1, 2) from a caller that does not own lock 1
    /// reverts, so the victim keeps the 1,000 votes and the gauge keeps the 1,000 PEG.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Reward reward = exploit.reward();
        VePeg peg = exploit.peg();

        vm.expectRevert(bytes("not owner"));
        exploit.run();

        // run() reverts as a whole: no lock minted, no PEG minted, nothing harvested.
        assertEq(reward.balanceOf(address(exploit)), 0, "caller got no PEG");
        assertEq(peg.votes(address(exploit)), 0, "caller has no votes");
        assertEq(peg.harvested(), 0, "nothing harvested");

        // Set up the same state directly and try the stolen delegation once more.
        peg.mintLock(VICTIM, 1, 1_000 ether);
        peg.mintLock(address(exploit), 2, 0);
        reward.mint(address(peg), 1_000 ether);
        vm.prank(address(exploit));
        vm.expectRevert(bytes("not owner"));
        peg.delegate(1, 2);

        assertEq(peg.votes(VICTIM), 1_000 ether, "victim keeps 1000 votes");
        assertEq(peg.power(1), 1_000 ether, "lock 1 keeps its weight");
        assertEq(peg.votes(address(exploit)), 0, "caller still has 0 votes");
        assertEq(reward.balanceOf(address(peg)), 1_000 ether, "gauge keeps 1000 PEG");

        vm.prank(address(exploit));
        peg.harvest();
        assertEq(reward.balanceOf(address(exploit)), 0, "caller harvests nothing");
        assertEq(reward.balanceOf(address(peg)), 1_000 ether, "gauge still full");
    }

    /// The lock owner can still delegate their own lock, and the votes and the harvest
    /// follow the delegation as before.
    function test_patched_ownerCanDelegateOwnLock() public {
        Reward reward = new Reward();
        VePeg peg = new VePeg(reward);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        peg.mintLock(alice, 1, 1_000 ether);
        peg.mintLock(bob, 2, 0);
        reward.mint(address(peg), 1_000 ether);

        vm.prank(alice);
        peg.delegate(1, 2);
        assertEq(peg.votes(alice), 0, "alice moved her votes");
        assertEq(peg.votes(bob), 1_000 ether, "bob received them");
        assertEq(peg.power(1), 0, "lock 1 weight moved");
        assertEq(peg.power(2), 1_000 ether, "lock 2 weight credited");
        assertEq(peg.ownerOf(1), alice, "nft stays with alice");

        // Alice cannot pull the weight back out of Bob's lock: she does not own lock 2.
        vm.prank(alice);
        vm.expectRevert(bytes("not owner"));
        peg.delegate(2, 1);

        vm.prank(bob);
        peg.harvest();
        assertEq(reward.balanceOf(bob), 1_000 ether, "delegatee harvests");
        assertEq(reward.balanceOf(address(peg)), 0, "gauge paid out");
    }
}
