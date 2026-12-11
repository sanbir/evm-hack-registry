// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SDLPoolPrimary.handleOutgoingRESDL
// also deletes tokenApprovals[id], the fix Stake.link shipped in commit dc86d4a.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/29738-a-user-can-steal-an-already-transfered-and-bridged-resdl-loc.sol";

// Patch verification for finding 29738 (stale reSDL approval survives bridging).
// The control (the lock is stolen on the original code) is the PoC's own test,
// test/29738-a-user-can-steal-an-already-transfered-and-bridged-resdl-loc_exp.sol.
//
// Run offline: forge test --offline -vv
contract StakeLinkApprovalPatchTest is Test {
    address internal constant VICTIM = address(0xBEEF);
    uint256 internal constant ID = 2;

    /// Same attack, patched pool: the approval is gone after the outgoing bridge, so the
    /// exploit's own check fails and the run reverts; the returned lock stays with the victim.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SDLPoolPrimary pool = e.pool();

        vm.expectRevert(bytes("approval cleared"));
        e.run();

        // The run was rolled back: lock 2 was never minted to the seller, nothing was stolen.
        assertEq(pool.ownerOf(ID), address(0), "nothing minted or stolen");
        assertEq(pool.tokenApprovals(ID), address(0), "no approval");

        // The attack's steps without the exploit's own check: the seller's alt account
        // still cannot move the lock once it has come back to the victim.
        Alt alt = e.alt();
        pool.mint(address(this), ID);
        pool.approve(address(alt), ID);
        pool.handleOutgoingRESDL(address(this), ID, VICTIM);
        assertEq(pool.tokenApprovals(ID), address(0), "approval cleared on bridge departure");
        pool.handleIncomingRESDL(VICTIM, ID);
        assertEq(pool.ownerOf(ID), VICTIM, "victim owns the returned lock");

        vm.expectRevert();
        alt.steal(pool, VICTIM, address(this), ID);
        assertEq(pool.ownerOf(ID), VICTIM, "victim still owns the lock");
        assertEq(pool.locks(ID), 1000, "lock intact");
    }

    /// Approvals still work while the lock stays on this chain, and an owner can bridge a
    /// lock out and back and then use it normally.
    function test_patched_approvalAndBridgeRoundTripStillWork() public {
        SDLPoolPrimary pool = new SDLPoolPrimary();
        address owner = address(0xA11CE);
        address spender = address(0xB0B);
        address buyer = address(0xCAFE);

        pool.mint(owner, ID);
        vm.prank(owner);
        pool.approve(spender, ID);
        assertEq(pool.tokenApprovals(ID), spender, "approval set");

        // An approved spender moves a lock that never left the chain.
        vm.prank(spender);
        pool.transferFrom(owner, buyer, ID);
        assertEq(pool.ownerOf(ID), buyer, "approved transfer works");
        assertEq(pool.tokenApprovals(ID), address(0), "approval consumed");

        // Bridge out and back: the owner keeps full control of the returned lock.
        pool.handleOutgoingRESDL(buyer, ID, buyer);
        assertEq(pool.ownerOf(ID), address(0), "lock left the chain");
        assertEq(pool.locks(ID), 0, "lock state cleared");
        pool.handleIncomingRESDL(buyer, ID);
        assertEq(pool.ownerOf(ID), buyer, "lock back with the buyer");
        assertEq(pool.locks(ID), 1000, "lock restored");

        vm.prank(buyer);
        pool.approve(spender, ID);
        vm.prank(spender);
        pool.transferFrom(buyer, owner, ID);
        assertEq(pool.ownerOf(ID), owner, "fresh approval after return works");
    }
}
