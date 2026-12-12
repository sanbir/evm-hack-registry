// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter.supply reads the
// rate with exchangeRateCurrent() (accrue, then read) instead of exchangeRateStored(),
// the mitigation in Sherlock issue #628. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/58378-lend-supplying-uses-an-outdated-exchange-rate.sol";

// Patch verification for finding 58378 (Lend-V2 H-9, stale exchange rate in supply).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58378-lend-supplying-uses-an-outdated-exchange-rate_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58378PatchTest is Test {
    address internal constant ALICE = address(0xA11cE);
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched router: the credit is computed at the accrued 1.01 rate, so it
    /// equals what the market minted; the redeem inside run() returns only the deposit and the
    /// run's over-credit check reverts. Alice's backing and the market's cash are untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        LToken lToken = e.lToken();
        LendStorage ls = e.lendStorage();
        CoreRouter router = e.router();

        vm.expectRevert(bytes("no over-credit"));
        e.run();

        assertEq(token.balanceOf(SINK), 0, "no theft marked");
        assertEq(e.netStolen(), 0, "nothing extracted");
        assertEq(token.balanceOf(address(lToken)), 900_000e18, "market cash intact");
        assertEq(lToken.accountTokens(address(router)), 1_000_000e18, "router lTokens intact");
        assertEq(ls.totalInvestment(ALICE, address(lToken)), 1_000_000e18, "Alice's record intact");
        assertEq(ls.totalInvestment(address(e), address(lToken)), 0, "no credit booked");
    }

    /// The same supply/redeem sequence done by hand on the patched router (no PoC asserts):
    /// the supplier is credited exactly the 100,000e18 lTokens the market minted, redeeming
    /// them returns the 101,000e18 deposit and nothing more, and Alice's 1,000,000e18
    /// lTokens stay fully backed, worth 1,010,000e18 with her interest.
    function test_patched_supplyCreditsWhatMarketMints() public {
        (MiniToken token, LToken lToken, LendStorage ls, CoreRouter router) = _market();
        address bob = address(0xB0B);
        token.mint(bob, 101_000e18);

        vm.startPrank(bob);
        token.approve(address(router), type(uint256).max);
        uint256 before = lToken.accountTokens(address(router));
        router.supply(101_000e18, address(token));
        uint256 minted = lToken.accountTokens(address(router)) - before;
        uint256 credit = ls.totalInvestment(bob, address(lToken));
        assertEq(minted, 100_000e18, "market mints at 1.01");
        assertEq(credit, minted, "credit == minted");

        router.redeem(credit, payable(address(lToken)));
        vm.stopPrank();

        assertEq(token.balanceOf(bob), 101_000e18, "deposit back, no gain");
        assertEq(ls.totalInvestment(bob, address(lToken)), 0, "credit fully redeemed");
        assertEq(lToken.accountTokens(address(router)), 1_000_000e18, "Alice fully backed");
        assertEq(lToken.exchangeRateStored(), 1.01e18, "Alice keeps her interest");
        assertEq(1_000_000e18 * lToken.exchangeRateStored() / 1e18, 1_010_000e18, "Alice's claim");
    }

    /// With no pending interest the patched supply behaves exactly as before: 1:1 credit.
    function test_patched_supplyWithoutPendingInterest() public {
        MiniToken token = new MiniToken();
        LToken lToken = new LToken(IERC20(address(token)), 1e18);
        LendStorage ls = new LendStorage();
        CoreRouter router = new CoreRouter(address(ls), address(0), address(0));
        ls.registerMarket(address(token), address(lToken));

        token.mint(address(this), 500e18);
        token.approve(address(router), type(uint256).max);
        router.supply(500e18, address(token));
        assertEq(ls.totalInvestment(address(this), address(lToken)), 500e18, "credit");
        assertEq(lToken.accountTokens(address(router)), 500e18, "minted");
        assertEq(token.balanceOf(address(lToken)), 500e18, "cash in market");
    }

    /// The PoC's pre-existing market: Alice's 1,000,000e18 lTokens backed by 900,000e18 cash
    /// and 100,000e18 borrows, with 10,000e18 of interest not yet accrued (1.00 -> 1.01).
    function _market() internal returns (MiniToken token, LToken lToken, LendStorage ls, CoreRouter router) {
        token = new MiniToken();
        lToken = new LToken(IERC20(address(token)), 1e18);
        ls = new LendStorage();
        router = new CoreRouter(address(ls), address(0), address(0));
        ls.registerMarket(address(token), address(lToken));
        token.mint(address(lToken), 900_000e18);
        lToken.seedMarket(address(router), 1_000_000e18, 100_000e18, 10_000e18);
        ls.seedInvestment(ALICE, address(lToken), 1_000_000e18);
        assertEq(lToken.exchangeRateStored(), 1e18, "setup: stale rate 1.00");
    }
}
