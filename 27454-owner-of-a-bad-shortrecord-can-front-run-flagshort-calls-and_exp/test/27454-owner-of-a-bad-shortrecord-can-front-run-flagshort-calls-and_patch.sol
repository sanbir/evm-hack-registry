// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): transferShortRecord
// reverts with InsufficientCollateral when collateral/debt is below the primary
// liquidation ratio of 4. Equality at 4 still transfers. Everything else is the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/27454-owner-of-a-bad-shortrecord-can-front-run-flagshort-calls-and.sol";

// Patch verification for finding 27454 (a bad ShortRecord NFT transfer cancels the
// id flagShort and liquidateSecondary are about to use). The control (the transfer
// succeeds and both calls revert on the original code) is the PoC's own test,
// test/27454-owner-of-a-bad-shortrecord-can-front-run-flagshort-calls-and_exp.sol.
//
// Run offline: forge test --offline -vv
contract DittoFrontrunFlagShortPatchTest is Test {
    /// Same attack, patched manager: the 500/1000 transfer reverts, so run() never
    /// cancels shortId1 and Bob is not left with a dead id.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("InsufficientCollateral"));
        e.run();

        assertEq(e.shortId1(), 0, "reverted run stored no short id");
        assertEq(e.shortId2(), 0, "no replacement id");
        assertFalse(e.bobFlagAttempt1Succeeded());
        assertFalse(e.bobLiquidateAttemptSucceeded());
        assertFalse(e.bobFlagAttempt2Succeeded());

        // The same steps outside the reverting run: the short stays Active under
        // Alice, and Bob can flag it and pass the liquidation gate.
        ShortRecordManager sm = e.sm();
        Actor alice = e.alice();
        Actor alice2 = e.aliceSecondAddr();

        uint256 id = alice.createShort(500, 1000);
        alice.mintNFT(id);
        uint256 nextBefore = sm.nextShortId();

        vm.expectRevert(bytes("InsufficientCollateral"));
        alice.transferFrom(address(alice2), id);

        (address owner, uint256 collateral, uint256 debt, uint256 flaggerId, ShortRecordManager.Status status) =
            sm.shortRecords(id);
        assertEq(owner, address(alice), "still Alice");
        assertEq(collateral, 500);
        assertEq(debt, 1000);
        assertEq(flaggerId, 0, "not flagged yet");
        assertEq(uint8(status), uint8(ShortRecordManager.Status.Active));
        assertEq(sm.nftOwner(id), address(alice));
        assertEq(sm.nextShortId(), nextBefore, "no replacement short");

        sm.flagShort(address(alice), id);
        sm.liquidateSecondary(address(alice), id);

        (,,, uint256 flagged, ShortRecordManager.Status statusAfter) = sm.shortRecords(id);
        assertEq(flagged, 1, "flag recorded on the original id");
        assertEq(uint8(statusAfter), uint8(ShortRecordManager.Status.Active), "id was not cancelled");
        console2.log("patched flaggerId");
        console2.log(flagged);
        console2.log("patched collateral");
        console2.log(collateral);
        console2.log("patched debt");
        console2.log(debt);
    }

    /// A short at the primary ratio still transfers. CR == 4 is allowed; CR just
    /// under it is not. 2000/1000 and 1500/1000 are still flaggable and revert.
    /// A flagged short is still rejected by the existing flagger check.
    function test_patched_healthyShortStillTransfers() public {
        ShortRecordManager sm = new ShortRecordManager();
        Actor alice = new Actor(sm);
        Actor bob = new Actor(sm);
        _transferAtPrimary(sm, alice, bob);
        _rejectUnderPrimary(sm, alice, bob, 3999);
        _rejectUnderPrimary(sm, alice, bob, 2000);
        _rejectUnderPrimary(sm, alice, bob, 1500);
        _rejectFlagged(sm, alice, bob);
    }

    function _transferAtPrimary(ShortRecordManager sm, Actor alice, Actor bob) internal {
        uint256 healthy = alice.createShort(4000, 1000);
        alice.mintNFT(healthy);
        alice.transferFrom(address(bob), healthy);

        (,,,, ShortRecordManager.Status oldStatus) = sm.shortRecords(healthy);
        assertEq(uint8(oldStatus), uint8(ShortRecordManager.Status.Cancelled));

        (address newOwner, uint256 col, uint256 debt, uint256 flagger, ShortRecordManager.Status newStatus) =
            sm.shortRecords(healthy + 1);
        assertEq(newOwner, address(bob));
        assertEq(col, 4000);
        assertEq(debt, 1000);
        assertEq(flagger, 0);
        assertEq(uint8(newStatus), uint8(ShortRecordManager.Status.Active));
        assertEq(sm.nftOwner(healthy + 1), address(bob));
        console2.log("healthy new collateral");
        console2.log(col);
        console2.log("healthy new debt");
        console2.log(debt);
    }

    function _rejectUnderPrimary(ShortRecordManager sm, Actor alice, Actor bob, uint256 collateral) internal {
        uint256 under = alice.createShort(collateral, 1000);
        alice.mintNFT(under);
        uint256 nextBefore = sm.nextShortId();
        vm.expectRevert(bytes("InsufficientCollateral"));
        alice.transferFrom(address(bob), under);
        (address still, uint256 col, uint256 debt,, ShortRecordManager.Status stillStatus) = sm.shortRecords(under);
        assertEq(still, address(alice));
        assertEq(col, collateral);
        assertEq(debt, 1000);
        assertEq(uint8(stillStatus), uint8(ShortRecordManager.Status.Active));
        assertEq(sm.nftOwner(under), address(alice));
        assertEq(sm.nextShortId(), nextBefore);
    }

    function _rejectFlagged(ShortRecordManager sm, Actor alice, Actor bob) internal {
        uint256 flaggedId = alice.createShort(4000, 1000);
        alice.mintNFT(flaggedId);
        sm.flagShort(address(alice), flaggedId);
        vm.expectRevert(bytes("CannotTransferFlaggedShort"));
        alice.transferFrom(address(bob), flaggedId);
    }
}
