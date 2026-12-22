// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Voter._processPendingRemovals
// takes a batch bound and resumes from a per-epoch cursor, and finalize() pays only after
// the last batch, as in BMX's fix (useboardwalk/deli-swap-contracts PR #32, commit 213b31d).
// Everything else is the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62810-h-3-dosed-voterfinalize-due-to-unbounded-pending-removals-la.sol";

// Patch verification for finding 62810 (unbounded pending removals in Voter.finalize).
// The control (finalize runs out of gas on the original code) is the PoC's own test,
// test/62810-h-3-dosed-voterfinalize-due-to-unbounded-pending-removals-la_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62810PatchTest is Test {
    uint256 constant N = 100 ether;
    address constant PAYEE = address(0xBEEF);

    /// Same attack, patched Voter: the 1.2M-gas finalize call now completes (one bounded
    /// batch), so the exploit's own `finalize did not revert` check fails and the run reverts.
    /// Nothing is left stuck: the whole run, including the 100e18 mint, is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Voter voter = e.voter();
        Reward token = e.token();

        vm.expectRevert(bytes("finalize did not revert"));
        e.run();

        assertFalse(e.finalized(), "run rolled back");
        assertEq(token.balanceOf(address(voter)), 0, "no rewards stuck on the voter");
        assertEq(voter.pendingCount(), 0, "no pending removals left behind");
    }

    /// The harm itself is gone: with the same three pending removals and the same 1.2M gas per
    /// call, repeated finalize calls each succeed, and the third one pays the payee 100e18.
    function test_patched_boundedFinalizeCallsPayTheRewards() public {
        Reward token = new Reward();
        Voter voter = new Voter(token, PAYEE);
        voter.enroll(address(0xA1));
        voter.enroll(address(0xA2));
        voter.enroll(address(0xA3));
        token.mint(address(voter), N);

        uint256 calls;
        while (voter.distributed() == 0) {
            uint256 g = gasleft();
            (bool ok,) = address(voter).call{gas: 1_200_000}(abi.encodeWithSelector(Voter.finalize.selector));
            assertTrue(ok, "each bounded finalize call fits the 1.2M stipend");
            emit log_named_uint("finalize call gas used", g - gasleft());
            calls++;
            assertLe(calls, 3, "one removal per call");
        }

        assertEq(calls, 3, "three calls for three removals");
        assertEq(voter.distributed(), N, "distributed");
        assertEq(token.balanceOf(PAYEE), N, "payee paid 100e18");
        assertEq(token.balanceOf(address(voter)), 0, "voter empty");
        assertEq(voter.pendingCount(), 0, "pending list cleared");
        assertEq(voter.pendingRemovalCursor(1), 0, "cursor reset");
        assertEq(voter.autoIndex(address(0xA1)), 0, "A1 removed");
        assertEq(voter.autoIndex(address(0xA2)), 0, "A2 removed");
        assertEq(voter.autoIndex(address(0xA3)), 0, "A3 removed");
        emit log_named_uint("finalize calls", calls);
        emit log_named_uint("payee balance", token.balanceOf(PAYEE));
    }

    /// With nothing pending, finalize pays in a single call, as before.
    function test_patched_finalizeWithNoPendingPaysAtOnce() public {
        Reward token = new Reward();
        Voter voter = new Voter(token, PAYEE);
        token.mint(address(voter), N);

        voter.finalize();

        assertEq(voter.distributed(), N, "distributed");
        assertEq(token.balanceOf(PAYEE), N, "payee paid");
    }
}
