// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DailyEpochGauge.unsubscribeHeavy()
// no longer runs the multi-day sync / accrue / claim walk on unsubscribe (rewards are forfeited,
// as Deli did in PR #30, "forfeit rewards in daily gauge for unsubscribe gas limit"). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62808-h-1-gas-consumed-in-notifyunsubscribe-is-underestimated-duri.sol";

// Patch verification for finding 62808 (notifyUnsubscribe gas above the Notifier's 300k cap).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62808-h-1-gas-consumed-in-notifyunsubscribe-is-underestimated-duri_exp.sol.
//
// Run offline: forge test --offline -vv
contract NotifyGasPatchTest is Test {
    uint256 constant TOKEN_ID = 2;
    uint256 constant LIQ = 1e22;
    bytes32 constant PID = bytes32(uint256(1));

    /// Same attack, patched gauge: notifyUnsubscribe now fits in the 300k stipend, so the
    /// exploit's own "notify must exceed 300k" precondition fails; replaying its force-unsubscribe
    /// step through the 300k-capped Notifier path leaves no phantom liquidity in the gauge.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        DailyEpochGauge gauge = exploit.gauge();
        PositionManagerAdapter adapter = exploit.adapter();
        PositionManager pm = exploit.pm();
        assertEq(gauge.poolLiquidity(PID), LIQ, "setup: token 2 booked");

        vm.expectRevert(bytes("notify must exceed 300k gas stipend"));
        exploit.run();

        // The cleanup the exploit measured is now cheap.
        adapter.notifyUnsubscribe(TOKEN_ID);
        uint256 used = adapter.lastNotifyGasUsed();
        emit log_named_uint("patched notifyUnsubscribe gas", used);
        assertLt(used, (pm.unsubscribeGasLimit() * 63) / 64, "notify fits the 63/64 stipend");
        assertEq(gauge.poolLiquidity(PID), 0, "token 2 removed from the gauge");

        // The exploit's force-unsubscribe step: fresh position, unsubscribe via the capped path.
        uint256 tid = 3;
        pm.mintAndSubscribe(tid, address(exploit), PID, LIQ);
        assertEq(gauge.poolLiquidity(PID), LIQ, "token 3 booked");
        pm.unsubscribe(tid);

        assertFalse(pm.isSubscribed(tid), "uniswap side unsubscribed");
        assertTrue(adapter.lastNotifySucceeded(), "notify completed under the cap");
        assertFalse(gauge.subscribed(tid), "gauge side unsubscribed too");
        assertEq(gauge.positionLiquidity(tid), 0, "no position liquidity left");
        assertEq(gauge.poolLiquidity(PID), 0, "no phantom pool liquidity");
    }

    /// The gauge still works for honest users: positions subscribe and add their liquidity,
    /// and unsubscribing one through the Notifier removes exactly that position's liquidity.
    function test_patched_subscribeAndUnsubscribeStillWork() public {
        DailyEpochGauge gauge = new DailyEpochGauge();
        PositionManagerAdapter adapter = new PositionManagerAdapter(gauge);
        PositionManager pm = new PositionManager(adapter);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");

        pm.mintAndSubscribe(10, alice, PID, 5e21);
        pm.mintAndSubscribe(11, bob, PID, 7e21);
        assertEq(gauge.poolLiquidity(PID), 12e21, "both positions booked");
        assertEq(gauge.dayBucket(10, 79), 80, "subscribe still fills the day buckets");

        pm.unsubscribe(10);
        assertFalse(pm.isSubscribed(10), "token 10 unsubscribed on the PM");
        assertFalse(gauge.subscribed(10), "token 10 unsubscribed in the gauge");
        assertEq(gauge.positionLiquidity(10), 0, "token 10 liquidity cleared");
        assertEq(gauge.poolLiquidity(PID), 7e21, "only bob's liquidity remains");
        assertTrue(gauge.subscribed(11), "bob untouched");
        assertEq(gauge.positionLiquidity(11), 7e21, "bob's liquidity untouched");

        // Re-subscribing the same token works after the cleanup.
        pm.mintAndSubscribe(10, alice, PID, 3e21);
        assertEq(gauge.poolLiquidity(PID), 10e21, "re-subscribe books the new liquidity");
    }
}
