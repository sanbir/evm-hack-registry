// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DefaultSession.assertionResolvedCallback
// returns without reverting when the assertion was already processed or the session's winners are
// already recorded, as Cyfrin recommends. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/65379-if-multiple-users-call-defaultsessionassertresults-all-but-t.sol";

// Patch verification for finding 65379 (all but the first assertResults caller lose their bonds).
// The control (B's bond is stuck on the original code) is the PoC's own test,
// test/65379-if-multiple-users-call-defaultsessionassertresults-all-but-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract DoubleAssertBondPatchTest is Test {
    uint256 internal constant SESSION = 1;
    uint256 internal constant BOND = 250e6;

    function _arrays(address winner) internal pure returns (address[] memory w, uint256[] memory xps, uint256[] memory times) {
        w = new address[](1);
        w[0] = winner;
        xps = new uint256[](1);
        xps[0] = 200;
        times = new uint256[](1);
        times[0] = 30;
    }

    /// Same run, patched DefaultSession: B's callback no longer reverts, so the oracle returns B's
    /// bond and the exploit's check that B's settle failed reverts the whole run. Then the same
    /// steps are replayed one by one to show the end state: both asserters have their bonds back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken usdc = e.usdc();
        MockOptimisticOracle oo = e.oo();
        DefaultSession ds = e.ds();
        Asserter userA = e.userA();
        Asserter userB = e.userB();

        vm.expectRevert(bytes("second settle callback must fail"));
        e.run();
        assertEq(usdc.balanceOf(address(oo)), 0, "run rolled back: oracle holds nothing");

        // The same calls run() makes, step by step, on the same contracts.
        e.sm().setState(SESSION, SessionManager.SessionState.Ended);
        (address[] memory w, uint256[] memory xps, uint256[] memory times) = _arrays(address(0xBEEF));
        usdc.mint(address(userA), BOND);
        usdc.mint(address(userB), BOND);
        bytes32 idA = userA.assert_(SESSION, w, xps, times);
        bytes32 idB = userB.assert_(SESSION, w, xps, times);
        assertEq(usdc.balanceOf(address(oo)), 2 * BOND, "oracle holds both bonds");

        assertTrue(oo.settle(idA, true), "A's callback succeeds");
        assertEq(ds.winnersLength(SESSION), 1, "winners recorded");
        assertEq(usdc.balanceOf(address(userA)), BOND, "A recovered bond");

        assertTrue(oo.settle(idB, true), "B's callback no longer reverts");
        assertEq(usdc.balanceOf(address(userB)), BOND, "B recovered bond");
        assertEq(usdc.balanceOf(address(oo)), 0, "no bond stuck on the oracle");
        assertEq(ds.winners(SESSION, 0), address(0xBEEF), "winners unchanged");
    }

    /// The patched DefaultSession still records results: a false assertion is deleted, the first
    /// true assertion records the winners, a later assertion with different winners cannot
    /// overwrite them, and a repeated callback for the same assertion is a no-op.
    function test_patched_firstTrueAssertionRecordsWinners() public {
        MockToken usdc = new MockToken();
        MockOptimisticOracle oo = new MockOptimisticOracle();
        SessionManager sm = new SessionManager();
        DefaultSession ds = new DefaultSession(address(usdc), address(oo), address(sm));
        Asserter liar = new Asserter(usdc, ds);
        Asserter honest = new Asserter(usdc, ds);
        Asserter late = new Asserter(usdc, ds);
        usdc.mint(address(liar), BOND);
        usdc.mint(address(honest), BOND);
        usdc.mint(address(late), BOND);

        (address[] memory w, uint256[] memory xps, uint256[] memory times) = _arrays(address(0xBEEF));
        (address[] memory wrong,,) = _arrays(address(0xBAD));

        // Not ended yet: assertions are rejected.
        vm.expectRevert(DefaultSession.GameNotEnded.selector);
        honest.assert_(SESSION, w, xps, times);
        sm.setState(SESSION, SessionManager.SessionState.Ended);

        // A false assertion resolves untruthfully: it is deleted and records nothing.
        bytes32 idLie = liar.assert_(SESSION, wrong, xps, times);
        assertTrue(oo.settle(idLie, false), "false resolution callback ok");
        assertEq(ds.winnersLength(SESSION), 0, "nothing recorded");
        (uint256 lieSession,,) = ds.assertions(idLie);
        assertEq(lieSession, 0, "false assertion deleted");

        // The honest assertion records the winners.
        bytes32 idHonest = honest.assert_(SESSION, w, xps, times);
        assertTrue(oo.settle(idHonest, true), "true resolution callback ok");
        assertEq(ds.winnersLength(SESSION), 1, "one winner");
        assertEq(ds.winners(SESSION, 0), address(0xBEEF), "honest winners recorded");
        assertEq(usdc.balanceOf(address(honest)), BOND, "honest bond returned");

        // A later assertion with different winners settles cleanly but does not overwrite them.
        bytes32 idLate = late.assert_(SESSION, wrong, xps, times);
        assertTrue(oo.settle(idLate, true), "late callback does not revert");
        assertEq(ds.winners(SESSION, 0), address(0xBEEF), "winners not overwritten");
        assertEq(usdc.balanceOf(address(late)), BOND, "late bond returned");
        vm.expectRevert(abi.encodeWithSelector(DefaultSession.AssertionNotInitialized.selector, idLate));
        ds.recordResults(SESSION, idLate);

        // A repeated callback for an already-resolved assertion is a no-op, not a revert.
        vm.prank(address(oo));
        ds.assertionResolvedCallback(idHonest, true);
        assertEq(ds.winners(SESSION, 0), address(0xBEEF), "still the same winners");

        // Only the oracle may call back.
        vm.expectRevert(abi.encodeWithSelector(DefaultSession.NotOptimisticOracle.selector, address(this)));
        ds.assertionResolvedCallback(idLate, true);
    }
}
