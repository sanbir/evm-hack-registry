// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SplitQueue.submitSplit()
// no longer charges the fixed 10-credit SPLIT_FEE; a split pays CONGESTION_FEE, the
// same congestion-priced fee the liquidation (any other transaction) pays, as the
// audit recommends. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/35023-h-2-split-transactions-fixed-fees-undercharge-block-stuff-do.sol";

// Patch verification for finding 35023 (Aleo H-2, fixed split fee bypasses congestion pricing).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35023-h-2-split-transactions-fixed-fees-undercharge-block-stuff-do_exp.sol.
//
// Run offline: forge test --offline -vv
contract SplitFeePatchTest is Test {
    /// Same attack, patched queue: the borrower's 80-credit budget (8 x the old fixed
    /// fee) cannot pay even one congestion-priced split, so run() reverts, no slot is
    /// taken, and the liquidation still lands and seizes the collateral.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Credits feeToken = e.feeToken();
        Credits collateral = e.collateral();
        SplitQueue queue = e.queue();
        Lending market = e.market();
        assertEq(feeToken.balanceOf(address(e)), 80_000_000, "setup: 80 credits for splits");

        // The first split now costs 200 credits: 80 - 200 underflows in transferFrom.
        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // Nothing was stuffed and the borrower kept nothing.
        assertEq(queue.txCount(), 0, "no block slot taken");
        assertEq(queue.splitFeesPaid(), 0, "no split fee recorded");
        assertEq(collateral.balanceOf(address(e)), 0, "borrower reclaimed nothing");
        assertEq(collateral.balanceOf(address(market)), 800_000_000, "collateral still in the market");
        assertEq(market.badDebt(), 0, "no bad debt booked");
        assertFalse(market.liquidated(), "position still open");

        // The liquidation finds free block space and seizes the 800 credits.
        // (The Exploit deployed the fee token, so it is the token's minting owner.)
        uint256 congestionFee = queue.CONGESTION_FEE();
        vm.prank(address(e));
        feeToken.mint(address(market), congestionFee);
        uint256 seized = market.liquidate(address(this));
        assertEq(seized, 800_000_000, "liquidator seized 800");
        assertEq(market.badDebt(), 200_000_000, "only the 200 shortfall remains");
        assertTrue(market.liquidated(), "position liquidated");
        vm.expectRevert(bytes("seized"));
        market.reclaim(address(e));
    }

    /// Splits still work: an honest split takes a block slot and pays the congestion fee.
    function test_patched_splitPaysCongestionFee() public {
        Credits fees = new Credits();
        SplitQueue queue = new SplitQueue(fees);
        address user = address(0xBEEF);
        fees.mint(user, 500_000_000);

        uint256 fee = queue.submitSplit(user);
        assertEq(fee, 200_000_000, "split charged the congestion fee");
        assertEq(fees.balanceOf(user), 300_000_000, "user paid 200 credits");
        assertEq(fees.balanceOf(address(queue)), 200_000_000, "queue received 200 credits");
        assertEq(queue.splitFeesPaid(), 200_000_000, "fee recorded");
        assertEq(queue.txCount(), 1, "split took one slot");
    }

    /// Filling the block with splits now costs the congestion price: 8 slots cost 1,600
    /// credits, twice the 800 credits of collateral the stuffing could protect.
    function test_patched_stuffingPaysCongestionPrice() public {
        Credits fees = new Credits();
        SplitQueue queue = new SplitQueue(fees);
        address spammer = address(0xBAD);
        uint256 cap = queue.MAX_TRANSACTIONS();
        fees.mint(spammer, queue.CONGESTION_FEE() * cap);

        for (uint256 i; i < cap; ++i) {
            queue.submitSplit(spammer);
        }
        assertEq(queue.txCount(), 8, "block full");
        assertEq(queue.splitFeesPaid(), 1_600_000_000, "8 splits paid 1,600 credits, not 80");
        assertEq(fees.balanceOf(spammer), 0, "spammer spent all 1,600");
        vm.expectRevert(bytes("full"));
        queue.submitSplit(spammer);
    }
}
