// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PendlePTOracle.latestAnswer
// no longer hardcodes the post-expiry PT rate to ptDecimals (1.0). It always uses
// Pendle's PT-to-SY rate, the fix Notional shipped in leveraged-vaults PR #98.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/35123-h-10-incorrect-assumption-that-pt-rate-is-10-post-expiry-she.sol";

/// A market that has not matured yet, to price the same PT before and after expiry.
contract FutureMarket is IPendleMarket {
    address public pt;
    uint256 public immutable expiryTs;

    constructor(address pt_, uint256 expiry_) {
        pt = pt_;
        expiryTs = expiry_;
    }

    function readTokens() external view returns (address sy, address pt_, address yt) {
        return (address(0), pt, address(0));
    }

    function expiry() external view returns (uint256) {
        return expiryTs;
    }
}

// Patch verification for finding 35123 (post-expiry PT rate hardcoded to 1.0).
// The control (the over-borrow happens on the original code) is the PoC's own test,
// test/35123-h-10-incorrect-assumption-that-pt-rate-is-10-post-expiry-she_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35123PatchTest is Test {
    int256 internal constant FAIR_PRICE = 3445683011303000000000;
    uint256 internal constant FAIR_BORROW = 3445683011;
    uint256 internal constant VAULT_USDC = 10_000_000_000;

    /// Same attack, patched oracle: the expired PT is priced at Pendle's 0.9598002817 rate,
    /// so the run's check that it got the 1.0 price fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken usdc = e.usdc();
        LeveragedVault vault = e.vault();
        PendlePTOracle oracle = e.oracle();

        assertEq(oracle.expiry(), 0, "market already expired");
        assertEq(oracle.latestAnswer(), FAIR_PRICE, "expired PT priced at the real rate");

        vm.expectRevert(bytes("hardcoded 1.0 price"));
        e.run();

        // Nothing left the vault: no over-borrow, no borrow at all, the PT is still the attacker's.
        assertEq(usdc.balanceOf(address(vault)), VAULT_USDC, "vault keeps all USDC");
        assertEq(usdc.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.borrowed(), 0, "no borrow recorded");
        assertEq(vault.collateral(address(e)), 0, "deposit rolled back");

        // The most 1 PT can borrow against the patched oracle is the fair amount.
        uint256 maxBorrow = vault.quoteBorrow(oracle.latestAnswer(), 1e18);
        assertEq(maxBorrow, FAIR_BORROW, "1 PT supports 3445683011 USDC units");
        assertLt(maxBorrow, e.BUGGY_BORROW(), "below the 1.0 borrow");
        console2.log("patched price of 1 PT (18 decimals)");
        console2.logInt(oracle.latestAnswer());
        console2.log("patched max borrow of 1 PT (USDC units)", maxBorrow);
    }

    /// An honest user can still deposit an expired PT and borrow: the vault pays out the
    /// real-rate value, 3445683011 USDC units for 1 PT.
    function test_patched_expiredPtBorrowsAtRealRate() public {
        BaseUsdFeed feed = new BaseUsdFeed();
        MiniToken pt = new MiniToken("PT weETH 27JUN2024", "PT-weETH", 18);
        MiniToken usdc = new MiniToken("USD Coin", "USDC", 6);
        PendleMarket market = new PendleMarket(address(pt));
        PendleRateOracle pendle = new PendleRateOracle();
        PendlePTOracle oracle = new PendlePTOracle(IPendleMarket(address(market)), feed, pendle, true);
        LeveragedVault vault = new LeveragedVault(oracle, pt, usdc);
        usdc.mint(address(vault), VAULT_USDC);

        address user = makeAddr("user");
        pt.mint(user, 2e18);
        vm.startPrank(user);
        pt.approve(address(vault), 2e18);
        vault.deposit(2e18);
        uint256 got = vault.borrowMax();
        vm.stopPrank();

        assertEq(oracle.latestAnswer(), FAIR_PRICE, "0.9598002817 * 3590 USD");
        assertEq(got, 2 * FAIR_BORROW, "2 PT borrow twice the fair amount");
        assertEq(usdc.balanceOf(user), 6891366022, "user received the fair borrow");
        assertEq(pt.balanceOf(address(vault)), 2e18, "collateral held");
    }

    /// The fix removes only the post-expiry shortcut: before maturity the oracle already used
    /// Pendle's rate, and crossing the expiry no longer jumps the price to 1.0.
    function test_patched_priceContinuousAcrossExpiry() public {
        BaseUsdFeed feed = new BaseUsdFeed();
        MiniToken pt = new MiniToken("PT weETH 27JUN2024", "PT-weETH", 18);
        PendleRateOracle pendle = new PendleRateOracle();
        uint256 maturity = block.timestamp + 30 days;
        FutureMarket market = new FutureMarket(address(pt), maturity);
        PendlePTOracle oracle = new PendlePTOracle(IPendleMarket(address(market)), feed, pendle, true);

        int256 before = oracle.latestAnswer();
        vm.warp(maturity);
        int256 atExpiry = oracle.latestAnswer();
        vm.warp(maturity + 7 days);
        int256 afterExpiry = oracle.latestAnswer();

        assertEq(before, FAIR_PRICE, "pre-expiry: Pendle rate");
        assertEq(atExpiry, FAIR_PRICE, "at expiry: still Pendle rate");
        assertEq(afterExpiry, FAIR_PRICE, "post-expiry: still Pendle rate, not 3590e18");
    }
}
