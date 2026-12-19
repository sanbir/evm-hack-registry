// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched AccountingEngine: settle surplus first, then require the remaining
// bad debt to cover debtAuctionBidSize (Open Dollar PR 253). The Exploit and
// the rest of the file are unchanged.
import "../patch/src/test/29348-h-02-missing-debt-check-lets-users-start-a-debt-auction-of-n.sol";

// Patch verification for Open Dollar H-02 (#29348).
// The control (the direct auctionDebt() call mints ODG for debt the settle
// erased) is the PoC's own test in
// test/29348-h-02-missing-debt-check-lets-users-start-a-debt-auction-of-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract AuctionDebtNoDebtCheckPatchTest is Test {
    /// Same attack, patched engine: settling the 100 rad surplus leaves no
    /// debt, so the post-settle check reverts and nothing is minted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(AccountingEngine.AccEng_InsufficientDebt.selector);
        e.run();

        assertEq(e.safeEngine().debtBalance(address(e.accountingEngine())), e.DEBT_AUCTION_BID_SIZE(), "debt unchanged");
        assertEq(e.safeEngine().coinBalance(address(e.accountingEngine())), e.DEBT_AUCTION_BID_SIZE(), "surplus unchanged");
        assertEq(e.accountingEngine().totalOnAuctionDebt(), 0, "no auction booked");
        assertEq(e.token().balanceOf(address(e)), 0, "no protocol tokens minted");
        assertEq(e.token().totalSupply(), 0, "supply unchanged");
    }

    /// Honest auction: 250 rad of bad debt and only 50 rad of surplus. Settling
    /// the surplus leaves 200, which still covers one 100 rad auction.
    function test_patched_residualDebtStillAuctions() public {
        ProtocolToken token = new ProtocolToken();
        SafeEngine safeEngine = new SafeEngine();
        DebtAuctionHouse dah = new DebtAuctionHouse(token);
        AccountingEngine accountingEngine = new AccountingEngine(safeEngine, dah, 100 ether, 500 ether);

        // createUnbackedDebt credits debt and coin separately.
        safeEngine.createUnbackedDebt(address(accountingEngine), address(accountingEngine), 50 ether);
        safeEngine.createUnbackedDebt(address(accountingEngine), address(0xBEEF), 200 ether);
        assertEq(safeEngine.debtBalance(address(accountingEngine)), 250 ether, "setup debt");
        assertEq(safeEngine.coinBalance(address(accountingEngine)), 50 ether, "setup surplus");

        address bidder = makeAddr("bidder");
        vm.prank(bidder);
        uint256 id = accountingEngine.auctionDebt();

        assertEq(id, 1, "auction id");
        assertEq(safeEngine.coinBalance(address(accountingEngine)), 0, "surplus settled");
        assertEq(safeEngine.debtBalance(address(accountingEngine)), 200 ether, "residual bad debt remains");
        assertEq(accountingEngine.totalOnAuctionDebt(), 100 ether, "auction covers 100 of the 200 left");
        assertEq(token.balanceOf(bidder), 500 ether, "bidder receives the auction mint");
        assertEq(token.totalSupply(), 500 ether, "only that mint");
    }

    /// Pre-settle debt covers the bid, but settling the surplus drops it below
    /// debtAuctionBidSize. The auction must not start, and the settle rolls back.
    function test_patched_shortfallAfterSettleReverts() public {
        ProtocolToken token = new ProtocolToken();
        SafeEngine safeEngine = new SafeEngine();
        DebtAuctionHouse dah = new DebtAuctionHouse(token);
        AccountingEngine accountingEngine = new AccountingEngine(safeEngine, dah, 100 ether, 500 ether);

        safeEngine.createUnbackedDebt(address(accountingEngine), address(accountingEngine), 50 ether);
        safeEngine.createUnbackedDebt(address(accountingEngine), address(0xBEEF), 99 ether);
        assertEq(safeEngine.debtBalance(address(accountingEngine)), 149 ether, "setup debt");

        vm.expectRevert(AccountingEngine.AccEng_InsufficientDebt.selector);
        accountingEngine.auctionDebt();

        assertEq(safeEngine.debtBalance(address(accountingEngine)), 149 ether, "settle rolled back");
        assertEq(safeEngine.coinBalance(address(accountingEngine)), 50 ether, "surplus rolled back");
        assertEq(accountingEngine.totalOnAuctionDebt(), 0, "no auction");
        assertEq(token.totalSupply(), 0, "no mint");
    }
}
