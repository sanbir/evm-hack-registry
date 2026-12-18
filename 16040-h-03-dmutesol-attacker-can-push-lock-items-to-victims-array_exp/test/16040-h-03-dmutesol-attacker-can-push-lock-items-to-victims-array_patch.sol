// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): dMute.RedeemTo sorts the requested
// indexes and swap-and-pops only those locks (O(indexes), no walk over the whole lock array),
// GetUnderlyingTokens reads a running total, and the gas probe measures that one-lock redeem.
// The Exploit and the attack it runs are byte-for-byte the vulnerable file.
import "../patch/src/test/16040-h-03-dmutesol-attacker-can-push-lock-items-to-victims-array.sol";

// Patch verification for finding 16040 (Code4rena 2023-03-mute H-03, dMute lock-array DoS).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/16040-h-03-dmutesol-attacker-can-push-lock-items-to-victims-array_exp.sol.
//
// Run offline: forge test --offline -vv
contract DMuteLockDosPatchTest is Test {
    uint256 constant ZK_BLOCK_GAS = 12_500_000;
    address constant VICTIM = address(0xA11CE);
    address constant ATTACKER = address(0xB0B);

    /// Same attack, patched dMute: redeeming one lock no longer costs more as the array grows,
    /// so the exploit's own check that the redeem exceeds zkSync block gas fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("DoS not demonstrated vs zkSync gas"));
        e.run();
        // Whole run rolled back: no inflated array, no gas figure recorded.
        assertEq(e.victimLocks(), 0, "no recorded inflation");
        assertEq(e.extrapolatedGas(), 0, "no DoS figure");
    }

    /// The real harm, against the real RedeemTo: an attacker pushes 5000 dust locks onto the
    /// victim's array; the victim still redeems their own lock far below the block gas limit
    /// and gets all 1000 MUTE back.
    function test_patched_victimRedeemsDespite5000SpamLocks() public {
        (MockMUTE mute, dMute dm) = _deploy();
        mute.mint(VICTIM, 1000 ether);
        vm.startPrank(VICTIM);
        mute.approve(address(dm), type(uint256).max);
        dm.LockTo(1000 ether, 1 weeks, VICTIM);
        vm.stopPrank();

        mute.mint(ATTACKER, 5000 * 100);
        vm.startPrank(ATTACKER);
        mute.approve(address(dm), type(uint256).max);
        for (uint256 i; i < 5000; i++) dm.LockTo(100, 1 weeks, VICTIM);
        vm.stopPrank();
        assertEq(dm.GetUserLockLength(VICTIM), 5001, "array inflated by the attacker");
        assertEq(dm.GetUnderlyingTokens(VICTIM), 1000 ether + 500_000, "running total");

        vm.warp(block.timestamp + 1 weeks);
        uint256[] memory idx = new uint256[](1);
        idx[0] = 0;
        vm.prank(VICTIM);
        uint256 g0 = gasleft();
        dm.RedeemTo(idx, VICTIM);
        uint256 used = g0 - gasleft();
        emit log_named_uint("RedeemTo gas, 1 of 5001 locks", used);

        assertLt(used, 200_000, "redeem cost independent of array length");
        assertLt(used, ZK_BLOCK_GAS, "fits a zkSync block");
        assertEq(mute.balanceOf(VICTIM), 1000 ether, "victim got their MUTE back");
        assertEq(dm.GetUserLockLength(VICTIM), 5000, "only the redeemed lock removed");
        assertEq(dm.GetUnderlyingTokens(VICTIM), 500_000, "running total after redeem");
        assertEq(dm.dMuteBalance(VICTIM), _spamMinted(5000), "victim's dMute burned for the lock only");
    }

    /// Honest flow: several locks, redeem an unsorted multi-index list, remaining locks and
    /// totals are right; locked or repeated indexes still revert.
    function test_patched_redeemUnsortedIndexesAndTotals() public {
        (MockMUTE mute, dMute dm) = _deploy();
        mute.mint(VICTIM, 60 ether);
        vm.startPrank(VICTIM);
        mute.approve(address(dm), type(uint256).max);
        dm.LockTo(10 ether, 1 weeks, VICTIM); // index 0
        dm.LockTo(20 ether, 52 weeks, VICTIM); // index 1 (still locked)
        dm.LockTo(30 ether, 2 weeks, VICTIM); // index 2
        vm.stopPrank();
        assertEq(dm.GetUnderlyingTokens(VICTIM), 60 ether, "total locked");

        vm.warp(block.timestamp + 2 weeks);

        uint256[] memory locked = new uint256[](1);
        locked[0] = 1;
        vm.prank(VICTIM);
        vm.expectRevert(bytes("LOCK_TIME"));
        dm.RedeemTo(locked, VICTIM);

        uint256[] memory dup = new uint256[](2);
        dup[0] = 2;
        dup[1] = 2;
        vm.prank(VICTIM);
        vm.expectRevert(bytes("DUP_INDEX"));
        dm.RedeemTo(dup, VICTIM);

        uint256[] memory idx = new uint256[](2);
        idx[0] = 2; // unsorted on purpose
        idx[1] = 0;
        vm.prank(VICTIM);
        dm.RedeemTo(idx, VICTIM);

        assertEq(mute.balanceOf(VICTIM), 40 ether, "10 + 30 redeemed");
        assertEq(dm.GetUserLockLength(VICTIM), 1, "one lock left");
        (uint256 amt, uint256 time,) = dm._userLocks(VICTIM, 0);
        assertEq(amt, 20 ether, "the 52-week lock is the one left");
        assertGt(time, block.timestamp, "and it is still locked");
        assertEq(dm.GetUnderlyingTokens(VICTIM), 20 ether, "running total");
        assertEq(dm.dMuteBalance(VICTIM), 20 ether, "dMute left: the 52-week lock mints 1:1");
    }

    function _deploy() internal returns (MockMUTE mute, dMute dm) {
        mute = new MockMUTE();
        dm = new dMute(mute);
    }

    function _spamMinted(uint256 n) internal pure returns (uint256) {
        uint256 amt = 100;
        uint256 lockTime = 1 weeks;
        uint256 maxLock = 52 weeks;
        return n * ((amt * ((lockTime * 1e18) / maxLock)) / 1e18); // timeToTokens(100, 1 week) per lock
    }
}
