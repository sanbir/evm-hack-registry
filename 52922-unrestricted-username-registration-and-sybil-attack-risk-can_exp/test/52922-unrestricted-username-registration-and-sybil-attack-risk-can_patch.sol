// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): registerPlayer now
// requires a valid AGE_SIGNER signature over msg.sender and one name per sender,
// matching Ludex Labs' PR 49 (Cantina finding 3.2.2) plus the one-registration
// cap from the recommendation and finding 3.4.1. Everything else is the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/52922-unrestricted-username-registration-and-sybil-attack-risk-can.sol";

// Patch verification for finding 52922 (unrestricted username registration).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52922-unrestricted-username-registration-and-sybil-attack-risk-can_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding52922PatchTest is Test {
    uint256 constant AGE_SIGNER_KEY = 1;

    function _ageSig(address player) internal pure returns (bytes memory) {
        bytes32 digest =
            keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", keccak256(abi.encodePacked(player))));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(AGE_SIGNER_KEY, digest);
        return abi.encodePacked(r, s, v);
    }

    /// Same attack, patched Riskiit: the first registerPlayer call has an empty
    /// signature, so run() reverts and alice stays free.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Riskiit r = e.riskiit();

        vm.expectRevert(bytes("age sig"));
        e.run();

        assertEq(r.ownerOf("alice"), address(0), "alice free");
        assertEq(r.ownerOf("bob"), address(0), "bob free");
        assertEq(r.ownerOf("charlie"), address(0), "charlie free");
        assertEq(r.registrationCount(address(e)), 0, "no names taken");
        assertFalse(r.hasRegistered(address(e)), "attacker unmarked");
        assertFalse(e.victim().blocked(), "victim not blocked");
    }

    /// An honest player with a KYC signature registers one name; a second name
    /// from the same sender reverts; a different signed sender can take another name.
    function test_patched_signedPlayerRegistersOneName() public {
        Riskiit r = new Riskiit();
        address dave = address(0xDA7E);
        address erin = address(0xE21);

        vm.prank(dave);
        r.registerPlayer("dave", true, _ageSig(dave));
        assertEq(r.ownerOf("dave"), dave, "dave owns dave");
        assertEq(r.registrationCount(dave), 1, "one registration");
        assertTrue(r.hasRegistered(dave), "dave marked");

        vm.prank(dave);
        vm.expectRevert(bytes("one name"));
        r.registerPlayer("erin", true, _ageSig(dave));
        assertEq(r.ownerOf("erin"), address(0), "erin still free");

        vm.prank(erin);
        r.registerPlayer("erin", true, _ageSig(erin));
        assertEq(r.ownerOf("erin"), erin, "erin owns erin");
        assertEq(r.registrationCount(erin), 1, "erin registered once");

        vm.prank(address(0xF00D));
        vm.expectRevert(bytes("age sig"));
        r.registerPlayer("frank", true, "");
        assertEq(r.ownerOf("frank"), address(0), "unsigned call takes nothing");
    }
}
