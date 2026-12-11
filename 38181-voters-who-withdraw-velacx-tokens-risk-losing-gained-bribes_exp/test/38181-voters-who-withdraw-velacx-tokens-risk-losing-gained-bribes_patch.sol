// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingEscrow.withdraw()
// records the token's owner in formerOwner[tokenId] just before the burn, and the bribe
// claim gate (Bribe.getRewardForOwner) also accepts that account for a burned token
// (never address(0)). Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the reset -> startCooldown -> withdraw run it performs.
import "../patch/src/test/38181-voters-who-withdraw-velacx-tokens-risk-losing-gained-bribes.sol";

// Patch verification for finding 38181 (bribes frozen after the veALCX exit sequence burns
// the token). The control (the bribe is frozen on the original code) is the PoC's own test,
// test/38181-voters-who-withdraw-velacx-tokens-risk-losing-gained-bribes_exp.sol.
//
// Run offline: forge test --offline -vv
contract BribeFrozenAfterWithdrawSequencePatchTest is Test {
    uint256 constant TOKEN_ID = 1;
    uint256 constant BRIBE = 100_000 ether;

    /// Same run, patched code: the bribe claim after the exit sequence now succeeds, so the
    /// PoC's own "harm not demonstrated" check reverts. Replaying the same steps (reset,
    /// startCooldown, withdraw, then claim) as the voter shows the 100k BAL reaches them.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockBAL bal = e.bal();
        VotingEscrow ve = e.ve();
        Bribe bribe = e.bribe();

        vm.expectRevert(
            bytes("harm not demonstrated: bribe claim should revert after the withdraw sequence burns the token")
        );
        e.run();

        // Rolled back: the voter still owns the token, the Bribe still holds the 100k BAL.
        assertTrue(ve.isApprovedOrOwner(address(e), TOKEN_ID), "token not burned after revert");
        assertEq(bribe.balanceHeld(), BRIBE, "bribe intact after revert");

        // The same steps run() takes: the documented exit sequence, then the claim.
        vm.startPrank(address(e));
        ve.reset(TOKEN_ID);
        ve.startCooldown(TOKEN_ID);
        ve.withdraw(TOKEN_ID);
        vm.stopPrank();
        assertFalse(ve.isApprovedOrOwner(address(e), TOKEN_ID), "token is burned");
        assertEq(ve.formerOwner(TOKEN_ID), address(e), "last owner recorded");

        bribe.getRewardForOwner(TOKEN_ID, address(e));
        assertEq(bal.balanceOf(address(e)), BRIBE, "voter receives the 100k BAL bribe");
        assertEq(bribe.balanceHeld(), 0, "nothing left frozen in the Bribe");
        assertEq(bribe.earned(TOKEN_ID), 0, "earned cleared");
    }

    /// The burned token's bribe is claimable ONLY by its last owner: a third party and
    /// address(0) are rejected, before and after the exit sequence; the claim pays once.
    function test_patched_onlyFormerOwnerCanClaimBurnedTokenBribe() public {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        MockBAL bal = new MockBAL();
        VotingEscrow ve = new VotingEscrow(TOKEN_ID, alice);
        Bribe bribe = new Bribe(ve, bal);
        bal.mint(address(bribe), BRIBE);
        bribe.notifyBribe(TOKEN_ID, BRIBE);

        // Live token: only the owner passes the gate.
        vm.expectRevert(bytes("not approved or owner"));
        bribe.getRewardForOwner(TOKEN_ID, bob);
        vm.expectRevert(bytes("not approved or owner"));
        bribe.getRewardForOwner(TOKEN_ID, address(0));

        vm.startPrank(alice);
        ve.reset(TOKEN_ID);
        ve.startCooldown(TOKEN_ID);
        ve.withdraw(TOKEN_ID);
        vm.stopPrank();
        assertEq(ve.idToOwner(TOKEN_ID), address(0), "burned");
        assertEq(ve.formerOwner(TOKEN_ID), alice, "alice recorded");

        // Burned token: still not bob, and not address(0) (which is now idToOwner).
        vm.expectRevert(bytes("not approved or owner"));
        bribe.getRewardForOwner(TOKEN_ID, bob);
        vm.expectRevert(bytes("not approved or owner"));
        bribe.getRewardForOwner(TOKEN_ID, address(0));
        assertEq(bribe.balanceHeld(), BRIBE, "griefers moved nothing");

        // The former owner gets exactly what the token earned, once.
        bribe.getRewardForOwner(TOKEN_ID, alice);
        assertEq(bal.balanceOf(alice), BRIBE, "alice paid");
        bribe.getRewardForOwner(TOKEN_ID, alice);
        assertEq(bal.balanceOf(alice), BRIBE, "second claim pays nothing more");
        assertEq(bal.balanceOf(bob), 0, "bob got nothing");
    }

    /// The honest order from the PoC's control still works on the patched code: claim while
    /// owner, then reset -> startCooldown -> withdraw; the exit sequence keeps its guards.
    function test_patched_claimThenExitSequenceStillWorks() public {
        MockBAL bal = new MockBAL();
        VotingEscrow ve = new VotingEscrow(TOKEN_ID, address(this));
        Bribe bribe = new Bribe(ve, bal);
        bal.mint(address(bribe), BRIBE);
        bribe.notifyBribe(TOKEN_ID, BRIBE);

        bribe.getRewardForOwner(TOKEN_ID, address(this));
        assertEq(bal.balanceOf(address(this)), BRIBE, "bribe received while owner");
        assertEq(bribe.balanceHeld(), 0, "bribe drained");

        // Guards unchanged: cooldown needs a reset, withdraw needs a cooldown and the owner.
        vm.expectRevert(bytes("must reset before cooldown"));
        ve.startCooldown(TOKEN_ID);
        vm.expectRevert(bytes("cooldown not started"));
        ve.withdraw(TOKEN_ID);

        ve.reset(TOKEN_ID);
        ve.startCooldown(TOKEN_ID);
        vm.prank(makeAddr("bob"));
        vm.expectRevert(bytes("not owner"));
        ve.withdraw(TOKEN_ID);

        ve.withdraw(TOKEN_ID);
        assertFalse(ve.isApprovedOrOwner(address(this), TOKEN_ID), "burned");
        assertEq(ve.formerOwner(TOKEN_ID), address(this), "last owner recorded");
    }
}
