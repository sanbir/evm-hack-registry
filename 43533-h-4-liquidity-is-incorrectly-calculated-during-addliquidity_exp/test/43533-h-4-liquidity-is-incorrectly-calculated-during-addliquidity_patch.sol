// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SolidlyV3AMO._addLiquidity
// quotes liquidity from usdAmount and the pool's 1 USD per liquidity price, the
// reduced-model form of the LiquidityAmounts quote Axion shipped in commit 324310c.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the attack it runs. AMOFixed is left as the original control.
import "../patch/src/test/43533-h-4-liquidity-is-incorrectly-calculated-during-addliquidity.sol";

// Patch verification for finding 43533 (H-4: liquidity incorrectly calculated during addLiquidity).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43533-h-4-liquidity-is-incorrectly-calculated-during-addliquidity_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43533PatchTest is Test {
    /// Same attack, patched AMO: the quote is 1,000, the mint spends the 1,000 USD,
    /// pool liquidity becomes 5,000, and run() reverts on require(..., "liq").
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 usd = e.usd();
        SolidlyV3Pool pool = e.pool();
        SolidlyV3AMO amo = e.amo();

        vm.expectRevert(bytes("liq"));
        e.run();

        // The run rolled back: constructor state only. AMO holds 0 USD, pool still 1,000.
        assertEq(usd.balanceOf(address(amo)), 0, "amo empty after rollback");
        assertEq(usd.balanceOf(address(pool)), 1000 ether, "pool usd after rollback");
        assertEq(pool.liquidity(), 1000 ether, "pool liquidity after rollback");
        assertFalse(amo.mintReverted(), "mint flag unset");

        // Replay the same unbalanced mint and the 1,000 USD add against the patched AMO.
        // The 1,000 USD now enters the pool instead of sitting in the AMO.
        ERC20 boost = e.boost();
        boost.mint(address(this), 3000 ether);
        boost.approve(address(pool), 3000 ether);
        pool.mintUnbalanced(3000 ether);
        usd.mint(address(amo), 1000 ether);
        amo.addLiquidity(1000 ether);
        assertEq(amo.quotedLiquidity(), 1000 ether, "fair quote");
        assertFalse(amo.mintReverted(), "mint succeeded");
        assertEq(usd.balanceOf(address(amo)), 0, "amo spent the 1000");
        assertEq(usd.balanceOf(address(pool)), 2000 ether, "pool received 1000");
        assertEq(pool.liquidity(), 5000 ether, "liquidity 4000 + 1000");
    }

    /// Honest addLiquidity still works: with or without a one-sided BOOST mint,
    /// 1,000 USD quotes 1,000 liquidity and the pool receives that 1,000 USD.
    function test_patched_addLiquiditySpendsTheUsd() public {
        ERC20 usd = new ERC20("USD");
        ERC20 boost = new ERC20("BOOST");
        SolidlyV3Pool pool = new SolidlyV3Pool(boost, usd);
        SolidlyV3AMO amo = new SolidlyV3AMO(boost, usd, pool);

        usd.mint(address(amo), 1000 ether);
        amo.addLiquidity(1000 ether);
        assertEq(amo.quotedLiquidity(), 1000 ether, "quote on a balanced pool");
        assertFalse(amo.mintReverted(), "balanced mint");
        assertEq(usd.balanceOf(address(amo)), 0, "amo empty after balanced add");
        assertEq(usd.balanceOf(address(pool)), 2000 ether, "pool 2000 after balanced add");

        boost.mint(address(this), 3000 ether);
        boost.approve(address(pool), 3000 ether);
        pool.mintUnbalanced(3000 ether);
        usd.mint(address(amo), 1000 ether);
        amo.addLiquidity(1000 ether);
        assertEq(amo.quotedLiquidity(), 1000 ether, "quote after one-sided mint");
        assertFalse(amo.mintReverted(), "unbalanced-state mint");
        assertEq(usd.balanceOf(address(amo)), 0, "amo empty after second add");
        assertEq(usd.balanceOf(address(pool)), 3000 ether, "pool 3000 after second add");
        assertEq(pool.liquidity(), 6000 ether, "1000 start + 1000 add + 3000 one-sided + 1000 add");
    }
}
