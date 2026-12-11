// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): delegation is removed from
// vePeg (no `delegate()`, `_delegate` or `_moveAllDelegates`), the fix Hyperstable shipped.
// The Exploit is the PoC's own, except that it reaches the old `delegate(uint256,uint256)`
// selector through the IvePegDelegation interface (same calldata).
import "../patch/src/test/57824-h-03-non-perpetual-locks-gaining-extra-delegation-power-pash.sol";

// Patch verification for finding 57824 (Hyperstable H-03, non-perpetual locks gaining
// delegation power). The control (the attack succeeds on the original code) is the
// PoC's own test, test/57824-h-03-non-perpetual-locks-gaining-extra-delegation-power-pash_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57824PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant DELEGATEE = 0x000000000000000000000000000000000000DeD1;

    /// Same attack, patched vePeg: the delegate call hits no function and reverts with
    /// empty data, so run() reverts and no delegation power reaches the delegatee.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vePeg ve = e.vuln();
        MarkerToken marker = e.marker();

        vm.expectRevert(bytes(""));
        e.run();

        // Nothing was delegated and no leaked power is booked.
        assertEq(ve.getVotes(DELEGATEE), 0, "delegatee has no delegated power");
        assertEq(ve.numCheckpoints(DELEGATEE), 0, "no delegation checkpoint written");
        assertEq(ve.delegates(address(e)), address(0), "no address-level delegate");
        assertEq(marker.balanceOf(SINK), 0, "no leaked power recorded");
        assertEq(e.delegatedPower(), 0, "delegatedPower not set");
        assertEq(e.leakedPower(), 0, "leakedPower not set");
    }

    /// The attack's exact calls, made directly by a lock owner: 1 perpetual lock (100e18)
    /// + 2 non-perpetual locks (50e18 each), then delegate through the perpetual lock.
    /// The call fails, and neither the delegatee nor anyone else gains the locks' power.
    function test_patched_delegationCannotMoveLockPower() public {
        vePeg ve = new vePeg();
        uint256 perpId = ve.createLock(address(this), 100e18, true);
        ve.createLock(address(this), 50e18, false);
        ve.createLock(address(this), 50e18, false);
        uint256 toId = ve.createLock(DELEGATEE, 100e18, true);

        (bool ok, bytes memory ret) =
            address(ve).call(abi.encodeWithSelector(IvePegDelegation.delegate.selector, perpId, toId));
        assertFalse(ok, "delegate(uint256,uint256) no longer exists");
        assertEq(ret.length, 0, "empty revert data");

        assertEq(ve.getVotes(DELEGATEE), 0, "delegatee gained nothing");
        assertEq(ve.getVotes(address(this)), 0, "owner's locks not booked to any delegate");
        assertEq(ve.delegates(address(this)), address(0), "no delegate recorded");
    }

    /// Honest lock flow still works: perpetual and non-perpetual locks are minted to their
    /// owners with their amounts, lock flags and per-owner token lists intact.
    function test_patched_lockCreationStillWorks() public {
        vePeg ve = new vePeg();
        uint256 perpId = ve.createLock(address(this), 100e18, true);
        uint256 np = ve.createLock(address(this), 50e18, false);
        uint256 other = ve.createLock(DELEGATEE, 7e18, true);

        assertEq(perpId, 1);
        assertEq(np, 2);
        assertEq(other, 3);
        assertEq(ve.tokenId(), 3, "id counter");

        assertEq(ve.idToOwner(perpId), address(this));
        assertEq(ve.idToOwner(np), address(this));
        assertEq(ve.idToOwner(other), DELEGATEE);
        assertEq(ve.ownerToNFTokenCount(address(this)), 2);
        assertEq(ve.ownerToNFTokenIdList(address(this), 0), perpId);
        assertEq(ve.ownerToNFTokenIdList(address(this), 1), np);
        assertEq(ve.ownerToNFTokenCount(DELEGATEE), 1);

        (int128 amtP, uint256 endP, bool perpP) = ve.locked(perpId);
        assertEq(amtP, 100e18);
        assertEq(endP, 0, "perpetual lock has no end");
        assertTrue(perpP);
        (int128 amtN, uint256 endN, bool perpN) = ve.locked(np);
        assertEq(amtN, 50e18);
        assertEq(endN, block.timestamp + 4 * 52 * 7 days, "non-perpetual lock ends in 4 years");
        assertFalse(perpN);
    }
}
