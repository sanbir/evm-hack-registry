// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LicredityPool._afterSwap no
// longer back-runs a fee-paying reverse swap when a swap ends below parity; it reverts with
// MinPriceNotMet(), the fix Licredity shipped in commit ddee552 (PR#61). Everything else is
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62349-self-triggered-licredity-afterswap-back-run-enables-lp-fee-f.sol";

// Patch verification for finding 62349 (self-triggered afterSwap back-run LP fee farming).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62349-self-triggered-licredity-afterswap-back-run-enables-lp-fee-f_exp.sol.
//
// Run offline: forge test --offline -vv
contract AfterSwapFeeFarmingPatchTest is Test {
    /// Same attack, patched pool: the push swap ends below 1, so afterSwap reverts it.
    /// No back-run fee leg is paid and the dominant LP's notional does not rise.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LicredityPool pool = e.pool();
        MockToken base = e.base();
        MockToken debt = e.debt();

        uint256 priceBefore = pool.price();
        uint256 notionalBefore = base.balanceOf(address(e)) + debt.balanceOf(address(e));
        assertEq(notionalBefore, 200 ether, "setup: attacker holds 100 base + 100 debt");

        vm.expectRevert(LicredityPool.MinPriceNotMet.selector);
        e.run();

        // Nothing moved: no fees accrued, no profit, balances and price unchanged.
        assertEq(e.profit(), 0, "no profit recorded");
        assertEq(e.notionalAfter(), 0, "run never completed");
        assertEq(base.balanceOf(address(e)) + debt.balanceOf(address(e)), notionalBefore, "attacker notional unchanged");
        assertEq(pool.lpFeesBase(), 0, "no push-leg LP fee");
        assertEq(pool.lpFeesDebt(), 0, "no back-run LP fee");
        assertEq(pool.baseAmountAvailable(), 0, "no back-run inventory");
        assertEq(pool.price(), priceBefore, "price unchanged");
        assertEq(base.balanceOf(address(pool)), 1000 ether, "pool base reserve intact");
        assertEq(debt.balanceOf(address(pool)), 1000 ether, "pool debt reserve intact");
    }

    function _freshPool() internal returns (MockToken base, MockToken debt, LicredityPool pool) {
        base = new MockToken();
        debt = new MockToken();
        pool = new LicredityPool(base, debt);
        base.mint(address(pool), 1000 ether);
        debt.mint(address(pool), 1000 ether);
        pool.setLp(address(this), 80 ether, 20 ether);
        base.mint(address(this), 100 ether);
        debt.mint(address(this), 100 ether);
        base.approve(address(pool), type(uint256).max);
        debt.approve(address(pool), type(uint256).max);
    }

    /// Honest swaps that keep price at or above 1 still work and still pay one LP fee
    /// per leg; a swap ending exactly at parity is allowed (the check is `price < 1`).
    function test_patched_swapsAtOrAboveParityStillWork() public {
        (MockToken base, MockToken debt, LicredityPool pool) = _freshPool();
        uint256 one = pool.ONE();

        // base -> debt, exact-in 1 base: price 1.001 -> exactly 1.000, allowed.
        (int256 a0, int256 a1) = pool.swap(true, int256(1 ether), address(this));
        assertEq(a0, int256(1 ether + 0.003 ether), "paid 1 base + 0.3% fee");
        assertEq(a1, -int256(1.001 ether), "received 1.001 debt");
        assertEq(pool.price(), one, "price ends exactly at parity");
        assertEq(pool.lpFeesBase(), 0.0024 ether, "80% of the single push-leg fee");
        assertEq(pool.lpFeesDebt(), 0, "no back-run fee leg");

        // debt -> base, exact-in 1 debt: price moves back up, fee paid in debt.
        pool.swap(false, int256(1 ether), address(this));
        assertGt(pool.price(), one, "price above parity");
        assertEq(pool.lpFeesDebt(), 0.0024 ether, "80% of the debt-leg fee");

        // The LP collects exactly the fees of the two honest swaps.
        uint256 baseBefore = base.balanceOf(address(this));
        uint256 debtBefore = debt.balanceOf(address(this));
        pool.collectLpFees(address(this));
        assertEq(base.balanceOf(address(this)) - baseBefore, 0.0024 ether, "base fees collected");
        assertEq(debt.balanceOf(address(this)) - debtBefore, 0.0024 ether, "debt fees collected");
    }

    /// Any swap that would leave price below 1 now reverts, whoever sends it.
    function test_patched_swapEndingBelowParityReverts() public {
        (, , LicredityPool pool) = _freshPool();
        uint256 priceBefore = pool.price();
        vm.expectRevert(LicredityPool.MinPriceNotMet.selector);
        pool.swap(true, int256(2 ether), address(this)); // drop 0.002 > 0.001 headroom
        assertEq(pool.price(), priceBefore, "price unchanged");
        assertEq(pool.lpFeesBase() + pool.lpFeesDebt(), 0, "no fees accrued");
    }
}
