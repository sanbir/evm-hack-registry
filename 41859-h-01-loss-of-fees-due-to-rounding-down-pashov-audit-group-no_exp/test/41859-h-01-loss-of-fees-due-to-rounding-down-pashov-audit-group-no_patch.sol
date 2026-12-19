// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FarmKeeper.SCALE_FACTOR
// is 1e18, the scale the deployed FarmKeeper uses for fees. Accrual and the LP
// claim both use that constant, so 1e6 * 1e18 / 2e18 credits 500_000 and the
// position that owns the liquidity is paid the 1e6 back. Everything else is the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/41859-h-01-loss-of-fees-due-to-rounding-down-pashov-audit-group-no.sol";

// Patch verification for finding 41859 (a 1 USDC fee accrues as 0).
// The control (the fee is collected and the LP is paid 0) is the PoC's own test,
// test/41859-h-01-loss-of-fees-due-to-rounding-down-pashov-audit-group-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41859PatchTest is Test {
    /// Same run, patched keeper: the quote is 500_000, so the exploit's check
    /// that it rounded to 0 reverts and the 1 USDC never leaves the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FarmKeeper keeper = e.keeper();
        USDCToken usdc = e.usdc();
        Pool pool = e.pool();

        assertEq(keeper.SCALE_FACTOR(), 1e18, "scale");
        assertEq(usdc.balanceOf(address(pool)), 1_000_000, "fee starts in the pool");
        assertEq(usdc.balanceOf(address(keeper)), 0, "keeper starts empty");
        assertEq(keeper.accFeePerShareForToken0(), 0, "acc starts at 0");

        vm.expectRevert(bytes("quote did not round to 0"));
        e.run();

        assertEq(usdc.balanceOf(address(pool)), 1_000_000, "fee stayed in the pool");
        assertEq(usdc.balanceOf(address(keeper)), 0, "keeper still empty");
        assertEq(keeper.accFeePerShareForToken0(), 0, "nothing accrued");
        assertEq(e.accrual(), 0, "run rolled back");
        assertEq(e.claimed(), 0, "no claim");
        assertEq(e.stuck(), 0, "nothing stuck");
        assertEq(e.shortfall(), 0, "no shortfall recorded");
        assertEq(e.profit(), 0, "no profit recorded");
        assertEq(usdc.balanceOf(address(e)), 0, "caller got nothing");

        console.log("pool still holds", usdc.balanceOf(address(pool)));
        console.log("keeper holds", usdc.balanceOf(address(keeper)));
        console.log("accFeePerShare", keeper.accFeePerShareForToken0());
    }

    /// Honest collect and claim. Two 1 USDC fees at liquidity 2e18 credit 500_000
    /// each, and the LP who owns the position is paid 2_000_000. The buy-and-burn
    /// branch still records the amount and does not credit LPs.
    function test_patched_feePerSharePaysTheCollectedUsdc() public {
        USDCToken usdc = new USDCToken();
        Pool pool = new Pool();
        FarmKeeper keeper = new FarmKeeper(usdc, address(pool));

        assertEq(keeper.SCALE_FACTOR(), 1e18, "scale");
        assertEq(keeper.liquidity(), 2e18, "liquidity");
        assertFalse(keeper.isInputToken0(), "LP branch");
        uint256 quote = keeper.mulDiv(1_000_000, keeper.SCALE_FACTOR(), keeper.liquidity());
        assertEq(quote, 500_000, "quote");

        usdc.mint(address(pool), 2_000_000);
        pool.approve(usdc, address(keeper), 2_000_000);

        keeper.collectFees(1_000_000);
        assertEq(keeper.accFeePerShareForToken0(), 500_000, "first accrual");
        assertEq(usdc.balanceOf(address(keeper)), 1_000_000, "first fee collected");
        assertEq(usdc.balanceOf(address(pool)), 1_000_000, "second fee still in the pool");

        keeper.collectFees(1_000_000);
        assertEq(keeper.accFeePerShareForToken0(), 1_000_000, "second accrual");
        assertEq(usdc.balanceOf(address(pool)), 0, "pool emptied");
        assertEq(usdc.balanceOf(address(keeper)), 2_000_000, "both fees held");

        uint256 paid = keeper.claim();
        assertEq(paid, 2_000_000, "LP paid both fees");
        assertEq(keeper.lastClaim(), 2_000_000, "last claim");
        assertEq(usdc.balanceOf(address(keeper)), 0, "keeper cleared");
        assertEq(usdc.balanceOf(address(this)), 2_000_000, "receiver");

        USDCToken usdc2 = new USDCToken();
        Pool pool2 = new Pool();
        FarmKeeper inputKeeper = new FarmKeeper(usdc2, address(pool2));
        inputKeeper.setInputToken(true);
        usdc2.mint(address(pool2), 1_000_000);
        pool2.approve(usdc2, address(inputKeeper), 1_000_000);
        inputKeeper.collectFees(1_000_000);
        assertEq(inputKeeper.lastAccrual(), 1_000_000, "input amount recorded");
        assertEq(inputKeeper.accFeePerShareForToken0(), 0, "input branch does not accrue");
        assertEq(usdc2.balanceOf(address(inputKeeper)), 1_000_000, "input tokens held");
        assertEq(inputKeeper.claim(), 0, "no LP payout on the input branch");

        console.log("quote", quote);
        console.log("acc after two fees", keeper.accFeePerShareForToken0());
        console.log("LP paid", paid);
    }
}
