// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MFDBase.claimBounty
// calls _beforeWithdrawExpiredLocks only when the lock is not being relocked, the
// fix Defi App shipped on the live Base staker. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/53445-relocking-through-mfdbaseclaimbounty-leads-to-accounting-err.sol";

// Patch verification for finding 53445 (claimBounty unstakes the gauge on relock).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53445-relocking-through-mfdbaseclaimbounty-leads-to-accounting-err_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53445PatchTest is Test {
    /// Same Exploit, patched MFDBase: claimBounty leaves the 100 DLP in the gauge,
    /// withdrawExpiredLocks succeeds, and the run's check that the user is still
    /// locked reverts. The stake inside run() is rolled back with that revert.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LpToken lp = e.lp();
        Gauge gauge = e.gauge();
        MFDBase staker = e.staker();

        vm.expectRevert(bytes("user still locked"));
        e.run();

        // run() reverted, so the stake never stuck: nothing is frozen on MFDBase.
        assertEq(lp.balanceOf(address(e)), 100 ether, "user still holds the mint");
        assertEq(lp.balanceOf(address(staker)), 0, "staker holds nothing");
        assertEq(gauge.balanceOf(address(staker)), 0, "gauge empty");
        assertEq(staker.locked(address(e)), 0, "no lock recorded");
        assertFalse(e.withdrawReverted(), "withdraw flag unset");
        console2.log("patched run reverted; user DLP", lp.balanceOf(address(e)));
        console2.log("staker DLP", lp.balanceOf(address(staker)));
    }

    /// Honest relock: claimBounty leaves the LP in the gauge, and the later
    /// withdraw returns the full 100 DLP. The non-relock path still unstakes.
    function test_patched_relockKeepsGaugeAndWithdrawWorks() public {
        LpToken lp = new LpToken();
        Gauge gauge = new Gauge(lp);
        MFDBase staker = new MFDBase(lp, gauge);
        lp.mint(address(this), 200 ether);

        lp.approve(address(staker), 100 ether);
        staker.stake(100 ether);
        staker.setAutoRelock(true);
        uint256 relocked = staker.claimBounty(address(this), true);
        assertEq(relocked, 100 ether, "relock amount");
        assertEq(staker.locked(address(this)), 100 ether, "still locked");
        assertEq(gauge.balanceOf(address(staker)), 100 ether, "gauge still holds the LP");
        assertEq(lp.balanceOf(address(staker)), 0, "staker holds no idle LP");

        staker.withdrawExpiredLocks();
        assertEq(lp.balanceOf(address(this)), 200 ether, "100 returned, 100 unused mint");
        assertEq(staker.locked(address(this)), 0, "cleared");
        assertEq(gauge.balanceOf(address(staker)), 0, "gauge empty after real withdraw");

        // Auto-relock off: claimBounty still unstakes, matching the original path.
        lp.approve(address(staker), 100 ether);
        staker.stake(100 ether);
        staker.setAutoRelock(false);
        staker.claimBounty(address(this), true);
        assertEq(gauge.balanceOf(address(staker)), 0, "unstaked when not relocking");
        assertEq(lp.balanceOf(address(staker)), 100 ether, "LP sits on the staker");
        assertEq(staker.locked(address(this)), 100 ether, "lock mapping unchanged by claim");
        console2.log("honest relock withdraw returned 100 DLP");
    }
}
