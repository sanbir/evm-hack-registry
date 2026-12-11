// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Token.addFounders seeds the
// founder schedule at `baseTokenId = 0` instead of `reservedUntilTokenId`, the fix Nouns
// Builder shipped in ourzora/nouns-protocol PR #122. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/29423-h-1-when-reserveduntiltokenid-100-first-funder-loss-1-nft-sh.sol";

// Patch verification for finding 29423 (H-1, Sherlock Nouns Builder 2023-09).
// The control (the founder loses a slot on the original code) is the PoC's own test,
// test/29423-h-1-when-reserveduntiltokenid-100-first-funder-loss-1-nft-sh_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding29423PatchTest is Test {
    function _countReachable(Token token, address founder) internal view returns (uint256 count) {
        for (uint256 id; id < 100; id++) {
            (address w, , ) = token.tokenRecipient(id);
            if (w == founder) count++;
        }
    }

    /// Same run, patched Token: the founder's first slot is written at id 0, not 200,
    /// so the exploit's check that slot 200 was scheduled fails and the run reverts.
    /// Scheduling the same founder (10%, reservedUntilTokenId = 200) gives all 10 slots.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        address founder = e.FOUNDER();

        vm.expectRevert(bytes("setup: slot 200 should have been scheduled for the founder"));
        e.run();
        assertEq(e.reachableSlotsForFounder(), 0, "run rolled back");

        // The exploit's own scheduling call, made directly against the patched Token.
        Token.FounderParams[] memory founders = new Token.FounderParams[](1);
        founders[0] = Token.FounderParams({
            wallet: founder, percent: e.FOUNDER_PCT(), vestExpiry: type(uint32).max
        });
        token.addFounders(founders, e.RESERVED_UNTIL_TOKEN_ID());

        (address wallet200, , ) = token.tokenRecipient(200);
        (address wallet0, , ) = token.tokenRecipient(0);
        assertEq(wallet200, address(0), "nothing written outside [0, 99]");
        assertEq(wallet0, founder, "slot 0 (the first slot) is the founder's");
        assertTrue(token.isForFounder(0), "token 0 goes to the founder");
        assertTrue(token.isForFounder(200), "token 200 (200 % 100 == 0) goes to the founder");

        uint256 reachable = _countReachable(token, founder);
        assertEq(reachable, 10, "founder reaches all 10 promised slots");
        console2.log("reachable founder slots (patched)", reachable);
    }

    /// Honest flow: several founders, any reservedUntilTokenId (below, at and above 100).
    /// Each founder gets exactly `percent` slots inside [0, 99], the schedule does not
    /// depend on reservedUntilTokenId, and real token ids map onto it via `% 100`.
    function test_patched_foundersGetFullAllocation() public {
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        uint256[5] memory reserved = [uint256(0), 50, 100, 200, 12_345];

        Token reference_ = new Token();
        Token.FounderParams[] memory founders = new Token.FounderParams[](2);
        founders[0] = Token.FounderParams({wallet: alice, percent: 10, vestExpiry: type(uint32).max});
        founders[1] = Token.FounderParams({wallet: bob, percent: 5, vestExpiry: type(uint32).max});
        reference_.addFounders(founders, 0);

        for (uint256 r; r < reserved.length; r++) {
            Token token = new Token();
            token.addFounders(founders, reserved[r]);

            assertEq(_countReachable(token, alice), 10, "alice: 10% = 10 of 100 slots");
            assertEq(_countReachable(token, bob), 5, "bob: 5% = 5 of 100 slots");
            (address w, , ) = token.tokenRecipient(reserved[r]);
            if (reserved[r] >= 100) assertEq(w, address(0), "no slot written at id >= 100");

            for (uint256 id; id < 100; id++) {
                (address a, , ) = token.tokenRecipient(id);
                (address b, , ) = reference_.tokenRecipient(id);
                assertEq(a, b, "same schedule for every reservedUntilTokenId");
            }
        }

        // Real token ids above 99 still resolve through `% 100`: alice's slots are
        // 0, 10, ..., 90, so token 1010 is hers and token 1001 is not a founder token.
        Token t = new Token();
        t.addFounders(founders, 200);
        assertTrue(t.isForFounder(1010), "token 1010 -> slot 10 -> alice");
        (address s1, , ) = t.tokenRecipient(1);
        assertEq(s1, bob, "bob's first slot is the next free id, 1");
        assertTrue(t.isForFounder(1001), "token 1001 -> slot 1 -> bob");
        assertFalse(t.isForFounder(1002), "slot 2 is not scheduled");
    }
}
