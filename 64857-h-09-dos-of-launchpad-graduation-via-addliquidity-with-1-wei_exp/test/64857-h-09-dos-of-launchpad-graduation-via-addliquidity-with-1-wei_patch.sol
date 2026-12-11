// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Launchpad._graduate only takes the
// router path (addLiquidity -> UniswapV2Library.quote) when both pair reserves are non-zero;
// with an empty or one-sided pair it bypasses the router (in GTE: transfer + pair.mint()), as
// the Code4rena H-09 recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/64857-h-09-dos-of-launchpad-graduation-via-addliquidity-with-1-wei.sol";

// Patch verification for finding 64857 (C4 2025-08 GTE H-09, graduation DOS via 1-wei donation + sync).
// The control (graduation is DOSed on the original code) is the PoC's own test,
// test/64857-h-09-dos-of-launchpad-graduation-via-addliquidity-with-1-wei_exp.sol.
//
// Run offline: forge test --offline -vv
contract GraduationDosPatchTest is Test {
    uint256 internal constant TOKENS_TO_LOCK = 1_000_000e18;
    uint256 internal constant QUOTE_TO_LOCK = 1_000_000e18;

    /// Same attack, patched Launchpad: graduation goes through despite the one-sided reserves,
    /// so the exploit's own "harm demonstrated" check fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Launchpad launchpad = e.launchpad();
        UniswapV2Pair pair = e.pair();
        MockERC20 quoteToken = e.quoteToken();
        MockERC20 launchToken = e.launchToken();

        vm.expectRevert(bytes("harm not demonstrated: graduation should DOS"));
        e.run();
        assertFalse(e.dosed(), "no DOS recorded");

        // Replay the attacker's two steps outside the reverted run: donate 1 wei of quote, sync.
        quoteToken.mint(address(this), 1);
        quoteToken.transfer(address(pair), 1);
        pair.sync();
        (uint112 r0, uint112 r1,) = pair.getReserves();
        assertTrue((r0 == 0 && r1 == 1) || (r1 == 0 && r0 == 1), "one-sided reserves (0, 1 wei)");

        // Graduation is no longer DOSed: it completes on the one-sided pair.
        launchpad.graduate(address(pair), address(launchToken), TOKENS_TO_LOCK, QUOTE_TO_LOCK);
        assertTrue(launchpad.graduated(), "graduated despite the donation");
        assertFalse(launchpad.graduationBlocked(), "not blocked");
        console2.log("patched: graduated on one-sided reserves r0/r1", uint256(r0), uint256(r1));
    }

    /// Honest graduation into a fresh, empty pair (0, 0) works.
    function test_patched_graduatesIntoEmptyPair() public {
        (MockERC20 launchToken,, UniswapV2Pair pair, Launchpad launchpad) = _fresh();
        (uint112 r0, uint112 r1,) = pair.getReserves();
        assertEq(uint256(r0) + uint256(r1), 0, "empty pair");

        launchpad.graduate(address(pair), address(launchToken), TOKENS_TO_LOCK, QUOTE_TO_LOCK);
        assertTrue(launchpad.graduated(), "graduated");
        assertFalse(launchpad.graduationBlocked(), "not blocked");
    }

    /// With two-sided reserves the router path is unchanged: quote() still runs (and still
    /// enforces its own checks), and graduation succeeds for a valid amount.
    function test_patched_twoSidedReservesStillUseRouterQuote() public {
        (MockERC20 launchToken, MockERC20 quoteToken, UniswapV2Pair pair, Launchpad launchpad) = _fresh();
        launchToken.mint(address(pair), 500e18);
        quoteToken.mint(address(pair), 250e18);
        pair.sync();

        // quote(0, ...) reverts with INSUFFICIENT_AMOUNT: the router path is still taken here.
        vm.expectRevert(bytes("graduation DOS: addLiquidity/quote failed"));
        launchpad.graduate(address(pair), address(launchToken), 0, QUOTE_TO_LOCK);
        assertFalse(launchpad.graduated(), "zero-amount graduation rejected by quote()");

        launchpad.graduate(address(pair), address(launchToken), TOKENS_TO_LOCK, QUOTE_TO_LOCK);
        assertTrue(launchpad.graduated(), "graduated via the router path");
    }

    function _fresh() internal returns (MockERC20 launchToken, MockERC20 quoteToken, UniswapV2Pair pair, Launchpad lp) {
        launchToken = new MockERC20("Launch", "LNCH");
        quoteToken = new MockERC20("Quote", "QUOTE");
        pair = new UniswapV2Pair();
        if (address(launchToken) < address(quoteToken)) {
            pair.initialize(address(launchToken), address(quoteToken));
        } else {
            pair.initialize(address(quoteToken), address(launchToken));
        }
        lp = new Launchpad();
    }
}
