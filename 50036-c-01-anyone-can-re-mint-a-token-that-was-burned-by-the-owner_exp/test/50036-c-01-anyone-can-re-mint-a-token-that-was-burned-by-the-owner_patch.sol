// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NFTShadow.burn re-locks the id
// with _setExtraData(tokenId, LOCKED) after an owner burns an unlocked token, as the
// Pashov Audit Group recommendation asks. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/50036-c-01-anyone-can-re-mint-a-token-that-was-burned-by-the-owner.sol";

// Patch verification for finding 50036 (NFTMirror C-01: anyone can re-mint a token burned
// by its owner). The control (the re-mint succeeds on the original code) is the PoC's own
// test, test/50036-c-01-anyone-can-re-mint-a-token-that-was-burned-by-the-owner_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding50036PatchTest is Test {
    /// Same run, patched NFTShadow: after the owner's burn the id is locked again, so the
    /// exploit's check that it stayed unlocked fails and the run is rolled back. Replaying
    /// the attack step by step, the attacker's re-mint reverts with CallerNotBeacon.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        NFTShadow shadow = e.shadow();
        uint256 id = e.TOKEN_ID();

        vm.expectRevert(bytes("should stay unlocked"));
        e.run();

        // The run was rolled back: the owner still holds the token, the attacker holds nothing.
        assertEq(shadow.ownerOf(id), address(e.ownerActor()), "owner keeps the token");
        assertTrue(shadow.exists(id), "token not burned");

        // The same attack, step by step without the exploit's own assertions.
        e.ownerActor().burn(shadow, id);
        assertFalse(shadow.exists(id), "burned");
        assertTrue(shadow.tokenIsLocked(id), "burned id is locked again");

        Attacker attacker = e.attacker();
        vm.expectRevert(bytes("CallerNotBeacon"));
        attacker.remint(shadow, address(attacker), id);

        // Burn is final for everyone but the beacon.
        assertFalse(shadow.exists(id), "still burned");
        assertEq(shadow.ownerOf(id), address(0), "attacker owns nothing");

        // A direct mint from any other caller is blocked too.
        vm.expectRevert(bytes("CallerNotBeacon"));
        shadow.mint(address(this), id);
        console2.log("patched: tokenIsLocked after owner burn", shadow.tokenIsLocked(id));
    }

    /// Honest flows still work on the patched contract: the beacon mints and unlocks, the owner
    /// burns the unlocked token, and the beacon (only the beacon) can mint the id again later.
    /// Locked tokens and fresh ids behave as before.
    function test_patched_ownerBurnAndBeaconRemintStillWork() public {
        Beacon beacon = new Beacon();
        NFTShadow shadow = new NFTShadow(address(beacon));
        beacon.setShadow(shadow);
        OwnerActor owner = new OwnerActor();

        // Fresh id: locked by default, non-beacon mint reverts, beacon mint works.
        assertTrue(shadow.tokenIsLocked(1), "fresh id locked");
        vm.expectRevert(bytes("CallerNotBeacon"));
        shadow.mint(address(this), 1);
        beacon.mintTo(address(owner), 1);
        assertEq(shadow.ownerOf(1), address(owner), "beacon mint");

        // Unlock, then the owner burns the unlocked token.
        beacon.unlockToken(1);
        assertFalse(shadow.tokenIsLocked(1), "unlocked");
        vm.expectRevert(bytes("not owner"));
        shadow.burn(1); // only the owner may burn an unlocked token
        owner.burn(shadow, 1);
        assertFalse(shadow.exists(1), "owner burn works");
        assertEq(shadow.ownerOf(1), address(0), "ownership cleared");
        assertTrue(shadow.tokenIsLocked(1), "re-locked after burn");

        // The beacon can bring the id back (e.g. when the original NFT is bridged again).
        beacon.mintTo(address(owner), 1);
        assertEq(shadow.ownerOf(1), address(owner), "beacon re-mint works");
        assertTrue(shadow.tokenIsLocked(1), "re-minted locked");

        // Locked tokens: the owner cannot burn, as before.
        vm.expectRevert(bytes("locked"));
        owner.burn(shadow, 1);
    }
}
