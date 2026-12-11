// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SuperDCACashback measures
// elapsed time, and the end-time cap, from max(trade.startTime, cashbackClaim.startTime),
// so time before the campaign start never counts. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    SuperDCACashback,
    USDCToken,
    SuperDCATradeMock
} from "../patch/src/test/63419-h-1-users-with-pre-campaign-trades-will-drain-cashback-funds.sol";

// Patch verification for finding 63419 H-1 (Super DCA cashback: pre-campaign trades
// claim retroactive cashback). The control (the attack succeeds on the original code)
// is the PoC's own test,
// test/63419-h-1-users-with-pre-campaign-trades-will-drain-cashback-funds_exp.sol.
//
// Run offline: forge test --offline -vv
contract SuperDCACashbackPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant USER = 0x2222222222222222222222222222222222222222;

    uint256 internal constant EPOCH = 1_000_000;
    uint256 internal constant CASHBACK_BIPS = 100; // 1%
    int96 internal constant MIN_RATE = 1e14;
    uint256 internal constant MAX_RATE = 1e16;
    int96 internal constant FLOW_RATE = 1e15; // 10 USDC of cashback per completed epoch
    uint256 internal constant POOL = 60_000_000; // 60 USDC
    uint256 internal constant NOW = 100_000_000; // room for trades 10+ epochs before the campaign

    USDCToken internal usdc;
    SuperDCATradeMock internal trades;
    SuperDCACashback internal cashback;

    function _deploy(uint256 campaignStart) internal {
        usdc = new USDCToken();
        trades = new SuperDCATradeMock();
        SuperDCACashback.CashbackClaim memory claim = SuperDCACashback.CashbackClaim({
            cashbackBips: CASHBACK_BIPS,
            duration: EPOCH,
            minRate: MIN_RATE,
            maxRate: MAX_RATE,
            startTime: campaignStart,
            timestamp: 0
        });
        cashback = new SuperDCACashback(address(usdc), address(trades), address(this), claim);
        usdc.mint(address(cashback), POOL);
    }

    /// Same attack, patched contract: the pre-campaign trade has 0 completed epochs since
    /// the campaign start, so claimAllCashback reverts NotClaimable and run() is rolled back.
    /// The same steps replayed outside run() show the pool keeps all 60 USDC.
    function test_patched_exploitBlocked() public {
        vm.warp(NOW);

        Exploit e = new Exploit();
        vm.expectRevert(SuperDCACashback.NotClaimable.selector);
        e.run();
        assertEq(e.buggyClaimed(), 0, "nothing claimed by run()");

        // Same timeline as run(): campaign started 0.5 epoch ago, trade started 5.5 epochs ago.
        uint256 campaignStart = NOW - EPOCH / 2;
        uint256 tradeStart = NOW - (11 * EPOCH) / 2;
        _deploy(campaignStart);
        trades.createTrade(ATTACKER, 1, tradeStart, 0, FLOW_RATE);

        (uint256 claimable, uint256 pending, uint256 claimed) = cashback.getTradeStatus(1);
        assertEq(claimable, 0, "no completed campaign epoch");
        assertEq(pending, 5_000_000, "pending covers only the 0.5 epoch since the campaign start");
        assertEq(claimed, 0, "nothing claimed");

        vm.prank(ATTACKER);
        vm.expectRevert(SuperDCACashback.NotClaimable.selector);
        cashback.claimAllCashback(1);

        assertEq(usdc.balanceOf(address(cashback)), POOL, "cashback pool keeps 60 USDC");
        assertEq(usdc.balanceOf(ATTACKER), 0, "attacker got nothing");
    }

    /// Honest flows still pay: a trade opened at the campaign start earns 10 USDC per
    /// completed epoch, and a pre-campaign trade earns for its campaign epochs only.
    function test_patched_campaignEpochsStillPay() public {
        vm.warp(NOW);
        uint256 campaignStart = NOW - (5 * EPOCH) / 2; // 2.5 epochs ago
        _deploy(campaignStart);
        trades.createTrade(USER, 1, campaignStart, 0, FLOW_RATE); // joins at the campaign start
        trades.createTrade(ATTACKER, 2, campaignStart - 10 * EPOCH, 0, FLOW_RATE); // 10 epochs before it

        (uint256 claimable, uint256 pending,) = cashback.getTradeStatus(1);
        assertEq(claimable, 20_000_000, "2 completed epochs = 20 USDC");
        assertEq(pending, 5_000_000, "half an epoch pending");

        vm.prank(USER);
        assertEq(cashback.claimAllCashback(1), 20_000_000, "campaign trade claims 20 USDC");
        assertEq(usdc.balanceOf(USER), 20_000_000, "user paid");

        // The pre-campaign trade gets the same 2 campaign epochs, not 12.
        vm.prank(ATTACKER);
        assertEq(cashback.claimAllCashback(2), 20_000_000, "pre-campaign trade paid for campaign time only");

        // A second claim in the same epoch has nothing left; the next epoch pays 10 more.
        vm.prank(USER);
        vm.expectRevert(SuperDCACashback.NotClaimable.selector);
        cashback.claimAllCashback(1);

        vm.warp(NOW + EPOCH);
        vm.prank(USER);
        assertEq(cashback.claimAllCashback(1), 10_000_000, "third epoch pays 10 USDC");
        assertEq(usdc.balanceOf(address(cashback)), POOL - 50_000_000, "pool paid exactly 50 USDC");
    }

    /// Ended trades: the end-time cap also counts from the campaign start. A trade that
    /// ran from 10 epochs before the campaign to 1.5 epochs into it earns 1 epoch; a trade
    /// that ended before the campaign earns nothing.
    function test_patched_endedTradesCappedAtCampaignTime() public {
        vm.warp(NOW);
        uint256 campaignStart = NOW - 5 * EPOCH;
        _deploy(campaignStart);
        trades.createTrade(ATTACKER, 1, campaignStart - 10 * EPOCH, campaignStart + (3 * EPOCH) / 2, FLOW_RATE);
        trades.createTrade(ATTACKER, 2, campaignStart - 10 * EPOCH, campaignStart - EPOCH, FLOW_RATE);

        vm.prank(ATTACKER);
        assertEq(cashback.claimAllCashback(1), 10_000_000, "1 full campaign epoch before the trade ended");

        (uint256 claimable, uint256 pending,) = cashback.getTradeStatus(2);
        assertEq(claimable + pending, 0, "trade ended before the campaign: nothing owed");
        vm.prank(ATTACKER);
        vm.expectRevert(SuperDCACashback.NotClaimable.selector);
        cashback.claimAllCashback(2);

        assertEq(usdc.balanceOf(address(cashback)), POOL - 10_000_000, "pool paid 10 USDC only");
    }
}
