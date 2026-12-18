// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenState records, per
// delegation, the purchased slice initProposed subtracted (min(purchased, amount)) and
// the reject path adds back only that slice, as SKALE's TokenLaunchLocker does after
// skale-manager#92 (_delegationAmount[delegationId] = fromLocked). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/13828-some-unlocked-tokens-can-become-locked-after-delegation-is-r.sol";

// Patch verification for finding 13828 (TokenState._cancel re-locks unlocked tokens).
// The control (the re-lock happens on the original code) is the PoC's own test,
// test/13828-some-unlocked-tokens-can-become-locked-after-delegation-is-r_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding13828PatchTest is Test {
    address internal constant SINK = address(0xCAFE);

    /// Same run, patched TokenState: the reject restores only the 40e18 purchased slice,
    /// so the exploit's check that the full 100e18 was re-locked fails and nothing is locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        TokenState ts = e.buggy();

        vm.expectRevert(bytes("full amount was not re-locked"));
        e.run();

        // The run was rolled back: nothing was re-locked and nothing recorded as harm.
        assertEq(e.reLocked(), 0, "no re-locked amount recorded");
        assertEq(e.purchasedAfter(), 0, "no purchased value recorded");
        assertEq(ts.balanceOf(address(e)), 0, "seed rolled back with the revert");

        // The same sequence the exploit performs, step by step on the patched code.
        ts.seed(address(this), 100 ether, 40 ether);
        assertEq(ts.withdrawable(address(this)), 60 ether, "60e18 withdrawable before the request");
        uint256 id = ts.propose(address(this), 100 ether);
        assertTrue(ts.isPurchasedOf(id), "mixed delegation still flagged purchased");
        assertEq(ts.purchasedOf(address(this)), 0, "40e18 purchased taken by the proposal");
        assertEq(ts.withdrawable(address(this)), 0, "all 100e18 locked while proposed");
        ts.reject(id);
        assertEq(uint256(ts.stateOf(id)), uint256(TokenState.State.COMPLETED), "completed");
        assertEq(ts.purchasedOf(address(this)), 40 ether, "only the 40e18 purchased slice returns");
        assertEq(ts.withdrawable(address(this)), 60 ether, "the 60e18 stay withdrawable");
        assertTrue(ts.transfer(SINK, 60 ether), "transfer of the 60e18 succeeds");
        assertEq(ts.balanceOf(SINK), 60 ether, "sink received the 60e18");
        assertEq(ts.balanceOf(address(this)), 40 ether, "the original 40e18 lock remains");
        vm.expectRevert(bytes("locked"));
        ts.transfer(SINK, 1);
    }

    /// A delegation fully covered by purchased tokens still returns all of them to
    /// purchased on reject, and a delegation of unlocked tokens returns to unlocked.
    function test_patched_rejectRestoresPreviousStatus() public {
        TokenState ts = new TokenState();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        // Fully purchased: 150 purchased, delegate 100 -> 50 left, reject -> 150 again.
        ts.seed(alice, 200 ether, 150 ether);
        uint256 a = ts.propose(alice, 100 ether);
        assertEq(ts.purchasedOf(alice), 50 ether, "100e18 taken from purchased");
        ts.reject(a);
        assertEq(ts.purchasedOf(alice), 150 ether, "all 100e18 return to purchased");
        assertEq(ts.withdrawable(alice), 50 ether, "the 50e18 unlocked are unchanged");

        // Nothing purchased: the delegation is unlocked tokens and returns to unlocked.
        ts.seed(bob, 100 ether, 0);
        uint256 b = ts.propose(bob, 100 ether);
        assertFalse(ts.isPurchasedOf(b), "not purchased");
        assertEq(ts.withdrawable(bob), 0, "locked while proposed");
        ts.reject(b);
        assertEq(ts.purchasedOf(bob), 0, "purchased stays 0");
        assertEq(ts.withdrawable(bob), 100 ether, "all 100e18 withdrawable again");
        vm.prank(bob);
        assertTrue(ts.transfer(SINK, 100 ether), "bob can move his tokens");
    }
}
