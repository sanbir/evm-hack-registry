// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidationSwap._swap takes
// expectedDy from a price fixed before the transaction (the pool's price_oracle(), the
// spot as of the start of the block) instead of get_dy on the live reserves. Everything
// else, including the Exploit and the attack it runs, is the vulnerable file unchanged.
import {
    Exploit,
    SwapToken,
    ConstantProductPool,
    LiquidationSwap
} from "../patch/src/test/66505-h-04-liquidationswap-at-risk-of-sandwich-attacks-due-to-spot.sol";

// Patch verification for finding 66505 (LiquidationSwap slippage floor taken from the spot).
// The control (the sandwich succeeds on the original code) is the PoC's own test,
// test/66505-h-04-liquidationswap-at-risk-of-sandwich-attacks-due-to-spot_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66505PatchTest is Test {
    /// Same attack, patched LiquidationSwap: the floor is 99% of the pre-transaction
    /// value (750 crvUSD for 1000 index at 0.75), the sandwiched swap returns 250, so the
    /// pool's slippage check reverts and the whole run() (front-run included) unwinds.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SwapToken index = e.index();
        SwapToken crv = e.crv();
        ConstantProductPool pool = e.pool();
        LiquidationSwap liq = e.liq();
        assertEq(pool.price_oracle(), 0.75 ether, "setup: oracle price 1500/2000");

        vm.expectRevert(bytes("slippage"));
        e.run();

        // The stability pool's index is unsold, nothing went out at the bad price.
        assertEq(index.balanceOf(address(liq)), 1000 ether, "seized index unsold");
        assertEq(crv.balanceOf(address(liq)), 0, "no crvUSD at the sandwiched price");
        assertEq(liq.crvOut(), 0, "crvOut not written");
        // The attacker gains nothing: still the 1000 index it started with, no crvUSD.
        assertEq(index.balanceOf(address(e)), 1000 ether, "attacker index unchanged");
        assertEq(crv.balanceOf(address(e)), 0, "attacker crvUSD unchanged");
        // The pool is untouched.
        assertEq(pool.reserve0(), 1500 ether, "reserve0");
        assertEq(pool.reserve1(), 2000 ether, "reserve1");
    }

    /// An honest liquidation of a clip that is small against the pool still sells:
    /// 10 index return 7.4626... crvUSD, above the 99% floor of 7.425.
    function test_patched_honestLiquidationStillSells() public {
        (SwapToken crv, SwapToken index, ConstantProductPool pool, LiquidationSwap liq) = _deploy(10 ether);
        uint256 quote = pool.get_dy(1, 0, 10 ether);
        uint256 floor = pool.price_oracle() * 10 ether / 1e18 * 9900 / 10000;
        assertEq(floor, 7.425 ether, "floor = 99% of 7.5");

        liq.liquidate();

        assertEq(liq.crvOut(), quote, "sold at the live quote");
        assertGe(liq.crvOut(), floor, "above the floor");
        assertEq(crv.balanceOf(address(liq)), quote, "crvUSD received");
        assertEq(index.balanceOf(address(liq)), 0, "index sold");
    }

    /// The oracle ignores trades in the current block but follows the market from the
    /// next block on, so a later liquidation is valued at the moved price.
    function test_patched_oracleFollowsPriceAcrossBlocks() public {
        (SwapToken crv, SwapToken index, ConstantProductPool pool, LiquidationSwap liq) = _deploy(10 ether);
        index.mint(address(this), 1000 ether);
        index.approve(address(pool), type(uint256).max);

        pool.exchange(1, 0, 1000 ether, 0); // same-block sale: spot 1000/3000
        assertEq(pool.price_oracle(), 0.75 ether, "same block: oracle unchanged");

        vm.roll(block.number + 1);
        assertEq(pool.price_oracle(), uint256(1000 ether) * 1e18 / 3000 ether, "next block: oracle = new spot");

        uint256 quote = pool.get_dy(1, 0, 10 ether);
        liq.liquidate();
        assertEq(liq.crvOut(), quote, "liquidation clears against the new price");
        assertEq(crv.balanceOf(address(liq)), quote, "crvUSD received");
    }

    function _deploy(uint256 seized)
        internal
        returns (SwapToken crv, SwapToken index, ConstantProductPool pool, LiquidationSwap liq)
    {
        crv = new SwapToken("crvUSD");
        index = new SwapToken("IDX");
        pool = new ConstantProductPool(crv, index);
        liq = new LiquidationSwap(pool, index);
        index.mint(address(pool), 2000 ether);
        crv.mint(address(pool), 1500 ether);
        pool.sync();
        index.mint(address(liq), seized);
    }
}
