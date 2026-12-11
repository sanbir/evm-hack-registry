// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Market.withdraw() checks the
// requested amount against collateral minus the pending intent fee, the "effective
// collateral" Perennial adopted in equilibria-xyz/perennial-v2 PR 566. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, Collateral, Market} from
    "../patch/src/test/45978-h-3-intent-orders-are-guaranteed-to-execute-but-fees-from-th.sol";

// Patch verification for finding 45978 (Perennial V2 intent fees ignored by the margin check).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45978-h-3-intent-orders-are-guaranteed-to-execute-but-fees-from-th_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45978PatchTest is Test {
    address internal constant LP = address(0xB0B);

    /// Same attack, patched Market: the full-margin withdrawal reverts because the 500
    /// pending fee is reserved, so the run is rolled back and nothing leaves the market.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Collateral token = e.token();
        Market market = e.market();
        assertEq(token.balanceOf(address(market)), 1000 ether, "setup: LP collateral");
        assertEq(token.balanceOf(address(e)), 100 ether, "setup: taker margin");

        vm.expectRevert(bytes("MarketInsufficientMarginError"));
        e.run();

        // The market keeps the LP's 1000, no referral was paid and no bad debt exists.
        assertEq(token.balanceOf(address(market)), 1000 ether, "LP collateral intact");
        assertEq(token.balanceOf(address(e)), 100 ether, "taker got nothing extra");
        assertEq(market.collateralOf(LP), 1000 ether, "LP account intact");
        assertEq(market.collateralOf(address(e)), 0, "no deposit, no debt");
        assertEq(market.claimable(address(e)), 0, "no referral claimable");
        assertEq(market.pendingFee(address(e)), 0, "no fee pending");
    }

    /// Honest flows still work: with no pending fee the whole deposit can be withdrawn;
    /// with a pending fee the free collateral above it can be withdrawn, the fee is then
    /// paid from the remaining collateral and the referral is backed by that fee.
    function test_patched_withdrawFreeCollateralAndSettleFee() public {
        Collateral token = new Collateral();
        Market market = new Market(token);
        token.mint(address(this), 1000 ether);
        token.approve(address(market), 1000 ether);

        // No intent: the full deposit comes back.
        market.deposit(address(this), 300 ether);
        market.withdraw(address(this), 300 ether);
        assertEq(market.collateralOf(address(this)), 0, "fully withdrawn");
        assertEq(token.balanceOf(address(this)), 1000 ether, "deposit returned");

        // Intent with a 500 pending fee on 700 of collateral: 200 is free.
        address referrer = address(0xBEEF);
        market.deposit(address(this), 700 ether);
        market.openAndCloseIntent(address(this), referrer, 5000 ether);
        assertEq(market.pendingFee(address(this)), 500 ether, "fee pending");

        vm.expectRevert(bytes("MarketInsufficientMarginError"));
        market.withdraw(address(this), 200 ether + 1);

        market.withdraw(address(this), 200 ether);
        assertEq(token.balanceOf(address(this)), 500 ether, "free collateral withdrawn");

        // Commit pays the fee from collateral; no bad debt.
        market.commit(address(this));
        assertEq(market.collateralOf(address(this)), 0, "fee paid, no bad debt");
        assertEq(market.claimable(referrer), 100 ether, "referral is 20% of the fee");
        assertEq(market.claimFee(referrer), 100 ether, "referral paid");
        assertEq(token.balanceOf(referrer), 100 ether, "referrer balance");
        assertEq(token.balanceOf(address(market)), 400 ether, "rest of the fee stays in the market");
    }
}
