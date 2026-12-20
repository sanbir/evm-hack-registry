// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): WrappedERC20.deposit
// always requires approvedRecipient[recipient], the approval check Sigma Prime
// recommended for DRV2-01. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/53724-bids-can-be-blocked-by-depositing-tokens-to-liquidator-sigma.sol";

// Patch verification for finding 53724 (wrapped deposit blocks a liquidator bid).
// The control (the unapproved wrap blocks the bid on the original code) is the PoC's
// own test, test/53724-bids-can-be-blocked-by-depositing-tokens-to-liquidator-sigma_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53724PatchTest is Test {
    uint256 internal constant SHORTFALL = 5_000 ether;
    uint256 internal constant DUST = 1 ether;

    /// Same attack, patched WrappedERC20: the unsolicited wrap reverts, so the
    /// bidder is never given a non-cash balance and the 5000 shortfall is not booked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        WrappedERC20 wrapped = e.wrapped();
        Liquidator liq = e.liq();
        Token cash = e.cash();

        vm.expectRevert(bytes("approval"));
        e.run();

        assertEq(wrapped.balanceOf(address(e)), 0, "no wrapped dust");
        assertEq(liq.cashCollected(), 0, "run rolled back before bid");
        assertEq(liq.uncovered(), 0, "no shortfall booked");
        assertEq(cash.balanceOf(address(liq)), 0, "liquidator holds no booked cash");
        assertFalse(e.bidBlocked(), "bidBlocked unset");
        assertEq(e.uncovered(), 0, "exploit uncovered unset");

        // Same wrap the exploit attempts, without run()'s later requires: deposit
        // itself reverts, then a cash-only bid still collects 5000.
        vm.startPrank(address(e));
        e.underlying().mint(address(e), DUST);
        e.underlying().approve(address(wrapped), DUST);
        vm.expectRevert(bytes("approval"));
        wrapped.deposit(address(e), DUST);
        vm.stopPrank();
        assertEq(wrapped.balanceOf(address(e)), 0, "still cash only");

        vm.startPrank(address(e));
        cash.mint(address(e), SHORTFALL);
        cash.approve(address(liq), SHORTFALL);
        liq.bid(SHORTFALL);
        vm.stopPrank();
        assertEq(liq.cashCollected(), SHORTFALL, "bid collected 5000");
        assertEq(liq.uncovered(), 0, "covered");
        assertEq(cash.balanceOf(address(liq)), SHORTFALL, "liquidator holds 5000 cash");
        console2.log("patched cashCollected", liq.cashCollected());
    }

    /// An honest recipient who called approveDeposit can still be credited, and a
    /// cash-only bidder can still bid 5000. needApproval=false no longer skips the check.
    function test_patched_approvedDepositAndBidStillWork() public {
        Token cash = new Token();
        Token underlying = new Token();
        WrappedERC20 wrapped = new WrappedERC20(underlying, false);
        Liquidator liq = new Liquidator(cash, wrapped);

        address bidder = address(this);
        wrapped.approveDeposit(true);

        underlying.mint(bidder, DUST);
        underlying.approve(address(wrapped), DUST);
        wrapped.deposit(bidder, DUST);
        assertEq(wrapped.balanceOf(bidder), DUST, "approved deposit credited");
        assertEq(underlying.balanceOf(address(wrapped)), DUST, "wrapper holds underlying");

        // A separate cash-only account can still bid.
        address other = address(0xBEEF);
        cash.mint(other, SHORTFALL);
        vm.startPrank(other);
        cash.approve(address(liq), SHORTFALL);
        liq.bid(SHORTFALL);
        vm.stopPrank();
        assertEq(liq.cashCollected(), SHORTFALL, "honest bid collected");
        assertEq(cash.balanceOf(address(liq)), SHORTFALL, "liquidator received 5000");
        assertEq(liq.uncovered(), 0, "honest bid covers");
    }
}
