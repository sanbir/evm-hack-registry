// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Wooracle.state() reports a price as
// feasible only when it lies within `bound` (1%) of a Chainlink reference price, and a token with
// no Chainlink feed is never feasible. This is the check WOOFi made mandatory in WooracleV2_2
// (woonetwork/WooPoolV2 PR #113). Everything else, including the pool and the Exploit, is
// byte-for-byte the vulnerable file.
import "../patch/src/test/31886-h-1-pool-can-be-drained-sherlock-woofi-swap-git.sol";

// Patch verification for finding 31886 (H-1, WOOFi Swap: pool can be drained).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/31886-h-1-pool-can-be-drained-sherlock-woofi-swap-git_exp.sol (test_exploit).
//
// Run offline: forge test --offline -vv
contract WooFiPoolDrainPatchTest is Test {
    uint64 constant COEFF = 99_000_000_000_000;
    uint128 constant MAX_GAMMA = 991_000_000_000_000_000;

    /// Same attack, patched oracle: WOO has no Chainlink feed in the PoC, so its Wooracle price
    /// is not feasible and the very first swap of the split dump reverts. Nothing moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 woo = e.woo();
        MockERC20 usdc = e.usdc();
        WooPool pool = e.pool();
        uint256 attackerWoo = woo.balanceOf(address(e));
        assertEq(attackerWoo, 100_000e18, "setup: attacker holds the 100,000 WOO to dump");

        vm.expectRevert(bytes("WooPool: !ORACLE_FEASIBLE"));
        e.run();

        // The pool keeps its full reserves and the price is untouched.
        (uint192 wooReserve,,,) = pool.tokenInfos(address(woo));
        (uint192 usdcReserve,,,) = pool.tokenInfos(address(usdc));
        assertEq(wooReserve, 200_000e18, "WOO reserve intact");
        assertEq(usdcReserve, 1_000_000e18, "USDC reserve intact");
        assertEq(woo.balanceOf(address(pool)), 200_000e18, "pool WOO balance intact");
        assertEq(woo.balanceOf(address(e)), attackerWoo, "attacker gained no WOO");
        assertEq(e.oracle().state(address(woo)).price, 1e8, "price not moved");
    }

    function _pool(bool withFeed)
        internal
        returns (MockERC20 woo, MockERC20 usdc, Wooracle oracle, WooPool pool)
    {
        woo = new MockERC20();
        usdc = new MockERC20();
        oracle = new Wooracle();
        pool = new WooPool(address(usdc), address(oracle));
        oracle.setState(address(woo), 1e8, 0, COEFF, true);
        if (withFeed) oracle.setCloPrice(address(woo), 1e8); // Chainlink says 1.0
        pool.setTokenInfo(address(woo), 0, MAX_GAMMA, type(uint128).max);

        woo.mint(address(this), 300_000e18);
        usdc.mint(address(this), 1_100_000e18);
        woo.approve(address(pool), type(uint256).max);
        usdc.approve(address(pool), type(uint256).max);
        pool.deposit(address(woo), 200_000e18);
        pool.deposit(address(usdc), 1_000_000e18);
    }

    /// Honest swaps both ways still work for a token with a Chainlink feed while the Wooracle
    /// price stays within 1% of it, with the same PMM math as before.
    function test_patched_swapsWithChainlinkFeedStillWork() public {
        (MockERC20 woo, MockERC20 usdc, Wooracle oracle, WooPool pool) = _pool(true);

        // Sell 1 WOO: gamma = 1 * 1.0 * 0.000099 -> quote = 1 - 0.000099 USDC, price -> 0.999901.
        uint256 usdcOut = pool.swap(address(woo), address(usdc), 1e18, 0, address(this));
        assertEq(usdcOut, 1e18 - 99e12, "quote out");
        assertEq(oracle.state(address(woo)).price, 99_990_100, "new price");
        assertTrue(oracle.state(address(woo)).woFeasible, "price still within 1% of Chainlink");

        // Buy WOO back with 1 USDC.
        uint256 wooOut = pool.swap(address(usdc), address(woo), 1e18, 0, address(this));
        assertApproxEqRel(wooOut, 1e18, 1e15, "about 1 WOO back");
        (uint192 wooReserve,,,) = pool.tokenInfos(address(woo));
        (uint192 usdcReserve,,,) = pool.tokenInfos(address(usdc));
        assertEq(wooReserve, 200_000e18 + 1e18 - wooOut, "WOO reserve accounting");
        assertEq(usdcReserve, 1_000_000e18 - usdcOut + 1e18, "USDC reserve accounting");
        assertEq(woo.balanceOf(address(pool)), wooReserve, "WOO balance == reserve");
    }

    /// With a Chainlink feed the split dump is cut off: the first 10,000 WOO piece still clears
    /// the per-swap maxGamma (and sells at the crashed price), but it pushes the Wooracle price
    /// out of the 1% band, so the next piece and the cheap buy-back both revert.
    function test_patched_splitDumpStoppedByChainlinkBound() public {
        (MockERC20 woo, MockERC20 usdc, Wooracle oracle, WooPool pool) = _pool(true);

        uint256 usdcOut = pool.swap(address(woo), address(usdc), 10_000e18, 0, address(this));
        assertEq(usdcOut, 100e18, "first piece sells 10,000 WOO for 100 USDC (gamma 0.99)");
        assertEq(oracle.state(address(woo)).price, 1e6, "price crashed to 0.01");
        assertFalse(oracle.state(address(woo)).woFeasible, "price now outside the Chainlink band");

        vm.expectRevert(bytes("WooPool: !ORACLE_FEASIBLE"));
        pool.swap(address(woo), address(usdc), 10_000e18, 0, address(this));

        vm.expectRevert(bytes("WooPool: !ORACLE_FEASIBLE"));
        pool.swap(address(usdc), address(woo), 5_050_505_050_505_050_505_050, 0, address(this));

        // The pool gained the 10,000 WOO; nothing was bought back.
        (uint192 wooReserve,,,) = pool.tokenInfos(address(woo));
        assertEq(wooReserve, 210_000e18, "WOO reserve only grew");
    }
}
