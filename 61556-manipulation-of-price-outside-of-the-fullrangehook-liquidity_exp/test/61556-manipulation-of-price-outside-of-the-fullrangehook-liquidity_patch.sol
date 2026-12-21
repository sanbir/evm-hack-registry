// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FullRangeHook.movePrice
// rejects a sqrt price outside ticks -887220..887220, the bound Paladin added in
// afterSwap (Valkyrie commit abbb673). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/61556-manipulation-of-price-outside-of-the-fullrangehook-liquidity.sol";

// Patch verification for finding 61556 (price outside the FullRangeHook ticks).
// The control (the out-of-range mint reverts on the original code) is the PoC's
// own test, test/61556-manipulation-of-price-outside-of-the-fullrangehook-liquidity_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61556PatchTest is Test {
    /// Same run, patched hook: movePrice refuses tick 887272, so the run reverts
    /// before the quote can collapse to 5. The pool stays at 1:1 and can still
    /// take the first 100+100 deposit.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FullRangeHook hook = e.hook();
        Token token0 = e.token0();
        Token token1 = e.token1();

        vm.expectRevert(bytes("Outside tick range"));
        e.run();

        assertEq(hook.sqrtPriceX96(), hook.SQRT_PRICE_1_1(), "price stayed at 1:1");
        assertFalse(hook.minted(), "attack did not mint");
        assertEq(hook.totalLp(), 0, "no LP from the rolled-back run");
        assertEq(token0.balanceOf(address(hook)), 0, "hook took no token0");
        assertEq(token1.balanceOf(address(hook)), 0, "hook took no token1");
        assertEq(token0.balanceOf(address(e)), 0, "run mints rolled back");

        // The same 100+100 first mint the control uses, now that the price is still in range.
        uint256 deposit = hook.DEPOSIT();
        token0.mint(address(this), deposit);
        token1.mint(address(this), deposit);
        token0.approve(address(hook), type(uint256).max);
        token1.approve(address(hook), type(uint256).max);

        uint128 quoted = hook.quote(deposit, deposit);
        assertGt(quoted, uint128(hook.MINIMUM_LIQUIDITY()), "in-range quote clears the minimum");
        uint256 minted = hook.mint(address(this), deposit, deposit);
        assertEq(minted, uint256(quoted) - hook.MINIMUM_LIQUIDITY(), "lp is liquidity minus 1000");
        assertEq(token0.balanceOf(address(hook)), deposit, "hook took token0");
        assertEq(token1.balanceOf(address(hook)), deposit, "hook took token1");
        assertTrue(hook.minted(), "first mint completed");
    }

    /// Honest flow: an in-range price move still writes sqrtPriceX96, the 1:1
    /// quote still clears MINIMUM_LIQUIDITY, and mint still credits LP.
    function test_patched_inRangeMintStillWorks() public {
        Token token0 = new Token();
        Token token1 = new Token();
        FullRangeHook hook = new FullRangeHook(token0, token1);
        uint256 deposit = hook.DEPOSIT();
        token0.mint(address(this), deposit);
        token1.mint(address(this), deposit);
        token0.approve(address(hook), type(uint256).max);
        token1.approve(address(hook), type(uint256).max);

        uint160 inRange = TickMath.getSqrtPriceAtTick(0);
        hook.movePrice(inRange);
        assertEq(hook.sqrtPriceX96(), inRange, "in-range movePrice writes the price");

        uint128 quoted = hook.quote(deposit, deposit);
        assertGt(quoted, uint128(hook.MINIMUM_LIQUIDITY()), "in-range liquidity clears the minimum");

        uint256 minted = hook.mint(address(this), deposit, deposit);
        assertEq(minted, uint256(quoted) - hook.MINIMUM_LIQUIDITY(), "lp is liquidity minus 1000");
        assertEq(hook.lpOf(address(this)), minted, "lp credited");
        assertEq(token0.balanceOf(address(hook)), deposit, "hook took token0");
        assertEq(token1.balanceOf(address(hook)), deposit, "hook took token1");
        assertEq(token0.balanceOf(address(this)), 0, "depositor spent token0");
        assertTrue(hook.minted(), "mint completed");

        vm.expectRevert(bytes("Outside tick range"));
        hook.movePrice(TickMath.getSqrtPriceAtTick(TickMath.MAX_TICK));
        assertEq(hook.sqrtPriceX96(), inRange, "out-of-range movePrice left the price unchanged");
    }
}
