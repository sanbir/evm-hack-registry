// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingEscrow.withdraw()
// records the account that burned the token in formerOwner[tokenId], and the bribe
// claim gate (Bribe.getRewardForOwner) also accepts that account for a burned token
// (never address(0)). Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/38175-loss-of-unclaimed-bribes-after-burning-vealcx-token-immunefi.sol";

// Patch verification for finding 38175 (bribes frozen after veALCX withdraw burns the token).
// The control (the bribe is frozen on the original code) is the PoC's own test,
// test/38175-loss-of-unclaimed-bribes-after-burning-vealcx-token-immunefi_exp.sol.
//
// Run offline: forge test --offline -vv
contract BribeFrozenAfterWithdrawPatchTest is Test {
    uint256 constant TOKEN_ID = 1;
    uint256 constant BRIBE = 100_000 ether;

    /// Same run, patched code: the bribe claim after withdraw() now succeeds, so the
    /// PoC's own "harm not demonstrated" check reverts. Replaying the same two steps
    /// (withdraw, then claim) as the token holder shows the 100k BAL reaches her.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockBAL bal = e.bal();
        VotingEscrow ve = e.ve();
        Bribe bribe = e.bribe();

        vm.expectRevert(bytes("harm not demonstrated: bribe claim should revert after withdraw burns the token"));
        e.run();

        // Rolled back: Alice still owns the token, the bribe still holds her 100k BAL.
        assertTrue(ve.isApprovedOrOwner(address(e), TOKEN_ID), "token not burned after revert");
        assertEq(bribe.balanceHeld(), BRIBE, "bribe intact after revert");

        // The same steps run() takes: withdraw the lock (burns the token), then claim.
        vm.prank(address(e));
        ve.withdraw(TOKEN_ID);
        assertFalse(ve.isApprovedOrOwner(address(e), TOKEN_ID), "token is burned");
        assertEq(ve.formerOwner(TOKEN_ID), address(e), "burner recorded");

        bribe.getRewardForOwner(TOKEN_ID, address(e));
        assertEq(bal.balanceOf(address(e)), BRIBE, "Alice receives her 100k BAL bribe");
        assertEq(bribe.balanceHeld(), 0, "nothing left frozen in the Bribe");
        assertEq(bribe.earned(TOKEN_ID), 0, "earned cleared");
    }

    /// The burned token's bribe is claimable ONLY by the account that burned it:
    /// a third party and address(0) are rejected, before and after the burn.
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

        vm.prank(alice);
        ve.withdraw(TOKEN_ID);
        assertEq(ve.idToOwner(TOKEN_ID), address(0), "burned");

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

    /// The honest order from the PoC's control still works on the patched code:
    /// claim while owner, then withdraw; only the owner can withdraw.
    function test_patched_claimThenWithdrawStillWorks() public {
        MockBAL bal = new MockBAL();
        VotingEscrow ve = new VotingEscrow(TOKEN_ID, address(this));
        Bribe bribe = new Bribe(ve, bal);
        bal.mint(address(bribe), BRIBE);
        bribe.notifyBribe(TOKEN_ID, BRIBE);

        bribe.getRewardForOwner(TOKEN_ID, address(this));
        assertEq(bal.balanceOf(address(this)), BRIBE, "bribe received while owner");
        assertEq(bribe.balanceHeld(), 0, "bribe drained");

        vm.prank(makeAddr("bob"));
        vm.expectRevert(bytes("not owner"));
        ve.withdraw(TOKEN_ID);

        ve.withdraw(TOKEN_ID);
        assertFalse(ve.isApprovedOrOwner(address(this), TOKEN_ID), "burned");
        assertEq(ve.formerOwner(TOKEN_ID), address(this), "burner recorded");
    }
}
