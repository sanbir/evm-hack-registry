// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OperationalTreasury.payOff caps
// feesUSD at the pnl before `pnl - feesUSD`, as the Pashov Audit Group recommendation asks.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/57743-h-06-payoff-underflow-in-operationaltreasury-locks-assets-pe.sol";

// Patch verification for finding 57743 (OperationalTreasury.payOff underflow locks the pool collateral).
// The control (payOff reverts and the 1,000 collateral stays locked on the original code) is the
// PoC's own test, test/57743-h-06-payoff-underflow-in-operationaltreasury-locks-assets-pe_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57743PatchTest is Test {
    /// Same run, patched treasury: payOff no longer reverts, so the exploit's check that it did
    /// (`require(payoffReverted, "payOff did not revert")`) fails and the run is rolled back.
    /// Then the same close is replayed on the same state: the position closes and the lock is released.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AssetToken token = e.token();
        Pool pool = e.pool();
        OperationalTreasury treasury = e.treasury();
        uint256 position = e.POSITION();
        address holder = e.HOLDER();

        vm.expectRevert(bytes("payOff did not revert"));
        e.run();

        // The run was rolled back as a whole: nothing was minted or locked, nothing moved.
        assertEq(token.balanceOf(address(pool)), 0, "run rolled back");
        assertFalse(e.payoffReverted(), "no revert recorded");

        // Rebuild the run's state (1,000 collateral locked for position 1) and close the position.
        token.mint(address(pool), 1000e18);
        pool.noteLock(position, 1000e18);
        (uint256 pnl, uint256 feesUSD) = treasury.preview(position);
        assertEq(pnl, 100e18, "pnl");
        assertEq(feesUSD, 202e18, "uncapped fee is still larger than the pnl");

        treasury.payOff(position, holder);

        assertTrue(pool.exercised(position), "position closed");
        assertEq(pool.lockedOf(position), 0, "lock released");
        assertEq(token.balanceOf(address(pool)), 900e18, "100 pnl left the pool, 900 stays as free liquidity");
        assertEq(treasury.collectedFees(address(token)), 100e18, "fee capped at the 100 pnl");
        assertEq(token.balanceOf(address(treasury)), 100e18, "treasury holds the capped fee");
        assertEq(token.balanceOf(holder), 0, "fair net is 0");
        console2.log("pool balance after close", token.balanceOf(address(pool)));
        console2.log("collected fees", treasury.collectedFees(address(token)));
    }

    /// When the fee is below the pnl the cap does nothing: payOff pays pnl - fee exactly as before.
    function test_patched_payOffPaysNetWhenFeeBelowPnl() public {
        AssetToken token = new AssetToken();
        Pool pool = new Pool(address(token));
        OperationalTreasury treasury = new OperationalTreasury(address(token), address(pool));
        address holder = address(0xBEEF);

        // Notional 100, strike 100, spot 150: pnl = 5,000, fee = 100 * 2% * 150 = 300.
        treasury.seed(1, address(0xa55), 100e18, 100e18, 150e18);
        token.mint(address(pool), 6000e18);
        pool.noteLock(1, 6000e18);

        (uint256 pnl, uint256 feesUSD) = treasury.preview(1);
        assertEq(pnl, 5000e18, "pnl");
        assertEq(feesUSD, 300e18, "fee");

        treasury.payOff(1, holder);

        assertEq(token.balanceOf(holder), 4700e18, "holder paid pnl - fee");
        assertEq(treasury.collectedFees(address(token)), 300e18, "full fee collected, not capped");
        assertEq(token.balanceOf(address(treasury)), 300e18, "treasury keeps the fee");
        assertEq(token.balanceOf(address(pool)), 1000e18, "pool keeps the rest");
        assertTrue(pool.exercised(1), "position closed");
        assertEq(pool.lockedOf(1), 0, "lock released");
    }
}
