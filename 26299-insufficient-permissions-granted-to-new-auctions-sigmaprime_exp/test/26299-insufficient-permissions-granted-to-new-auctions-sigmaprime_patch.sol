// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CollateralManager
// .reopenToNewAuction grants AUCTION_LOCKER to the auction it stores, the grant
// Term Finance shipped in TermRepoCollateralManager.reopenToNewAuction.
// Everything else is the vulnerable file, including Exploit and CollateralManagerFixed.
import "../patch/src/test/26299-insufficient-permissions-granted-to-new-auctions-sigmaprime.sol";

// Patch verification for finding 26299 (reopenToNewAuction omits AUCTION_LOCKER).
// The control (4,000 stays stuck on the original code) is the PoC's own test,
// test/26299-insufficient-permissions-granted-to-new-auctions-sigmaprime_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding26299PatchTest is Test {
    uint256 internal constant AMOUNT = 4_000 ether;

    /// Same run, patched manager: the auction receives AUCTION_LOCKER, complete()
    /// settles the bid, and the exploit's check that settlement reverted fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("complete succeeded"));
        e.run();

        // The run was rolled back. Nothing was left deployed, and nothing is stuck.
        assertEq(address(e.token()), address(0), "token rolled back");
        assertEq(address(e.manager()), address(0), "manager rolled back");
        assertEq(address(e.auction()), address(0), "auction rolled back");
        assertEq(e.stuck(), 0, "nothing recorded as stuck");
        assertFalse(e.completeReverted(), "complete flag rolled back");
        assertFalse(e.refundReverted(), "refund flag rolled back");
        console2.log("patched run reverted; stuck recorded");
        console2.log(e.stuck());
    }

    /// A reopened auction can settle a bid into the manager, and a later reopen
    /// can refund a bid. An address without AUCTION_LOCKER still cannot lock.
    function test_patched_reopenedAuctionCanSettleOrRefund() public {
        CollateralToken token = new CollateralToken();
        CollateralManager manager = new CollateralManager();

        TermAuction settling = new TermAuction(manager, token);
        token.mint(address(this), AMOUNT);
        manager.reopenToNewAuction(address(settling));
        assertTrue(manager.hasRole(manager.AUCTION_LOCKER(), address(settling)), "settling auction granted");
        assertEq(manager.currentAuction(), address(settling), "settling auction linked");

        token.approve(address(settling), AMOUNT);
        settling.lockBid(AMOUNT);
        assertEq(token.balanceOf(address(settling)), AMOUNT, "4,000 escrowed");
        settling.complete();

        assertTrue(settling.completed(), "auction completed");
        assertEq(settling.escrow(), 0, "escrow cleared");
        assertEq(token.balanceOf(address(settling)), 0, "auction released the bid");
        assertEq(token.balanceOf(address(manager)), AMOUNT, "4,000 moved to the manager");

        TermAuction refunding = new TermAuction(manager, token);
        token.mint(address(this), AMOUNT);
        manager.reopenToNewAuction(address(refunding));
        assertTrue(manager.hasRole(manager.AUCTION_LOCKER(), address(refunding)), "refunding auction granted");
        assertEq(manager.currentAuction(), address(refunding), "refunding auction linked");
        // The first auction keeps the role. The shipped grant does not revoke it.
        assertTrue(manager.hasRole(manager.AUCTION_LOCKER(), address(settling)), "first grant remains");

        token.approve(address(refunding), AMOUNT);
        refunding.lockBid(AMOUNT);
        refunding.refund(address(this));
        assertEq(refunding.escrow(), 0, "refund cleared escrow");
        assertFalse(refunding.completed(), "refund is not a completion");
        assertEq(token.balanceOf(address(refunding)), 0, "auction returned the bid");
        assertEq(token.balanceOf(address(this)), AMOUNT, "bidder refunded 4,000");
        assertEq(token.balanceOf(address(manager)), AMOUNT, "settled 4,000 stays with the manager");

        vm.expectRevert(bytes("missing role"));
        manager.auctionLockCollateral(address(this), address(token), AMOUNT);
        console2.log("settled with manager");
        console2.log(token.balanceOf(address(manager)));
        console2.log("refunded to bidder");
        console2.log(token.balanceOf(address(this)));
    }
}
