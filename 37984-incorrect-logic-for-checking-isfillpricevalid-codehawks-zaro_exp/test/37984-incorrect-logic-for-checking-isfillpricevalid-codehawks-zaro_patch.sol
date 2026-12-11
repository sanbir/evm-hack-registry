// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {Test} from "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): isFillPriceValid in
// SettlementBranch.fillOffchainOrders lets a buy order fill when fill <= target and a
// sell order fill when fill >= target, the condition Zaros later shipped. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import {
    SettlementBranch,
    Exploit
} from "../patch/src/test/37984-incorrect-logic-for-checking-isfillpricevalid-codehawks-zaro.sol";

// Patch verification for finding 37984 (Zaros isFillPriceValid comparisons backwards).
// The control (the take-profit is skipped on the original code) is the PoC's own test,
// test/37984-incorrect-logic-for-checking-isfillpricevalid-codehawks-zaro_exp.sol.
//
// Run offline: forge test --offline -vv
contract IsFillPriceValidPatchTest is Test {
    uint256 internal constant ACCOUNT_ID = 1;

    /// Same run, patched branch: the take-profit SELL at 130 fills when the market
    /// reports 140, so the exploit's check that it was skipped reverts.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        SettlementBranch branch = exploit.branch();

        vm.expectRevert(bytes("expected take-profit to be wrongly skipped (bug)"));
        exploit.run();

        // The run was rolled back: no position, no order left behind.
        assertEq(branch.orderCount(), 0, "run rolled back");

        // The same trade on the patched branch: the take-profit fills at the peak.
        branch.openPosition(ACCOUNT_ID, 1000e18, 100e18);
        uint256 id = branch.createOffchainOrder(-1, 130e18);
        uint256[] memory ids = new uint256[](1);
        ids[0] = id;
        branch.fillOffchainOrders(ids, 140e18);

        (, uint256 target, bool filled) = branch.orders(id);
        assertEq(target, 130e18, "target");
        assertTrue(filled, "take-profit sell at 130 fills when the price is 140");
        assertEq(branch.unrealizedPnl(ACCOUNT_ID, 140e18), 40_000e18, "profit available at the fill");
    }

    /// The patched check fills each side only when the price is on the trader's side of
    /// the target (inclusive), skips (without reverting) when it is not, keeps processing
    /// the rest of the batch, and never fills an order twice.
    function test_patched_ordersFillOnlyAtOrBetterThanTarget() public {
        SettlementBranch branch = new SettlementBranch();
        uint256 buyLimit = branch.createOffchainOrder(int128(1e18), 100e18); // buy at 100 or lower
        uint256 sellTp = branch.createOffchainOrder(-1e18, 130e18); // sell at 130 or higher

        uint256[] memory ids = new uint256[](2);
        ids[0] = buyLimit;
        ids[1] = sellTp;

        // Price 110: above the buy target and below the sell target -> both skipped.
        branch.fillOffchainOrders(ids, 110e18);
        assertFalse(_filled(branch, buyLimit), "buy not filled above its target");
        assertFalse(_filled(branch, sellTp), "sell not filled below its target");

        // Price 100: buy fills exactly at its target, sell still skipped; no revert.
        branch.fillOffchainOrders(ids, 100e18);
        assertTrue(_filled(branch, buyLimit), "buy fills at its target");
        assertFalse(_filled(branch, sellTp), "sell still below its target");

        // Price 130: sell fills exactly at its target; the filled buy is skipped.
        branch.fillOffchainOrders(ids, 130e18);
        assertTrue(_filled(branch, sellTp), "sell fills at its target");

        // A buy below the market and a sell above it fill on the first good price.
        uint256 buyLow = branch.createOffchainOrder(int128(1e18), 95e18);
        uint256 sellHigh = branch.createOffchainOrder(-1e18, 150e18);
        uint256[] memory one = new uint256[](1);
        one[0] = buyLow;
        branch.fillOffchainOrders(one, 90e18);
        assertTrue(_filled(branch, buyLow), "buy fills below its target");
        one[0] = sellHigh;
        branch.fillOffchainOrders(one, 160e18);
        assertTrue(_filled(branch, sellHigh), "sell fills above its target");
    }

    function _filled(SettlementBranch branch, uint256 id) internal view returns (bool filled) {
        (,, filled) = branch.orders(id);
    }
}
