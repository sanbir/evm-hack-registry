// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): price() keeps one 1e36 scale per
// inverted feed and converts to the output decimals once, MixBytes' recommended fold.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    IFeed,
    MockFeed,
    ChainlinkCompositeOracleProvider,
    Lender,
    Stable
} from "../patch/src/test/62663-flawed-precision-and-scaling-logic-in-price-mixbytes-none-nu.sol";

// Patch verification for finding 62663 (inverted-feed scale in ChainlinkCompositeOracleProvider.price).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62663-flawed-precision-and-scaling-logic-in-price-mixbytes-none-nu_exp.sol.
//
// Run: forge test --offline -vv
contract Finding62663PatchTest is Test {
    uint256 constant FAIR_PRICE = 25e16; // 0.5 * 0.5 in 18 decimals

    /// Same attack, patched oracle: the borrow mints the fair 2.5e17, so the PoC's own
    /// `require(got == BUGGY_BORROW)` reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Stable stable = e.stable();
        assertEq(e.oracle().price(), FAIR_PRICE, "patched price is fair");

        vm.expectRevert(bytes("buggy borrow"));
        e.run();

        // The inflated 2.5e35 mint did not happen.
        assertEq(stable.balanceOf(address(e)), 0, "attacker holds no stable");
        assertEq(stable.totalSupply(), 0, "no stable issued");
        emit log_named_uint("patched price()", e.oracle().price());
        emit log_named_uint("vulnerable mint (not reached)", e.BUGGY_BORROW());
    }

    /// The lender still works: a 1-unit borrow mints exactly the fair amount, equal to the
    /// report's reference fold that the PoC computes in fairPrice().
    function test_patched_borrowMintsFairAmount() public {
        Exploit e = new Exploit();
        ChainlinkCompositeOracleProvider oracle = e.oracle();
        Lender lender = e.lender();
        Stable stable = e.stable();

        assertEq(oracle.decimals(), 18, "output decimals = asset decimals for an inverted last feed");
        assertEq(oracle.price(), e.fairPrice(), "matches the reference fold");

        uint256 minted = lender.borrow(1e18);
        assertEq(minted, FAIR_PRICE, "fair borrow");
        assertEq(stable.balanceOf(address(this)), FAIR_PRICE, "borrower paid the fair amount");

        // Borrowing scales linearly with collateral at the fair price.
        uint256 minted2 = lender.borrow(4e18);
        assertEq(minted2, 1e18, "4 units of collateral at $0.25 borrow 1 stable");
        emit log_named_uint("1-unit borrow", minted);
    }

    /// A single inverted feed also gives the fair 1/2 price (scale does not depend on feed count).
    function test_patched_singleInvertedFeedIsFair() public {
        OneFeedOracle oracle = new OneFeedOracle(IFeed(address(new MockFeed())));
        assertEq(oracle.price(), 5e17, "1 / $2 = 0.5 in 18 decimals");
    }
}

/// Test helper: the patched oracle with one inverted feed instead of two (same price()).
contract OneFeedOracle is ChainlinkCompositeOracleProvider {
    constructor(IFeed feed) ChainlinkCompositeOracleProvider(feed) {
        feeds.pop();
    }
}
