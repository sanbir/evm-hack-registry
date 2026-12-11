// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool.getRedeemAmount prices a
// BondToken redeem off the pool's current collateral level, tvl / (bondSupply * 100), as the
// deployed Plaza Pool does, instead of the post-redemption projection
// (tvl - amount * 100) / ((bondSupply - amount) * 100). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {Exploit, Usd, Pool} from "../patch/src/test/49239-h-10-users-can-sell-bondtoken-at-a-higher-price-by-manipulat.sol";

/// Runs the Exploit's three calls (quote, buy 10 leverage, redeem 50 bonds, sell the leverage)
/// without its asserting `require`s, on a fresh patched pool with the same opening state, so
/// the patched payouts can be read.
contract SameSequence {
    Usd public usd;
    Pool public pool;

    constructor() {
        usd = new Usd();
        pool = new Pool(usd);
        usd.mint(address(this), 11220);
        usd.approve(address(pool), type(uint256).max);
        pool.init(11000, 100, 100, address(this));
    }

    function run() external returns (uint256 fair, uint256 bondsOut, uint256 levOut, uint256 cash) {
        fair = pool.getRedeemAmount(0, 50);
        pool.buyLeverage(10);
        bondsOut = pool.redeem(0, 50);
        levOut = pool.redeem(1, 10);
        cash = usd.balanceOf(address(this)) - 220;
    }
}

// Patch verification for finding 49239 (Plaza BondToken redeemed above the 120% line after a
// leverage buy). The control (the attack succeeds on the original code) is the PoC's own test,
// test/49239-h-10-users-can-sell-bondtoken-at-a-higher-price-by-manipulat_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49239PatchTest is Test {
    /// Same attack, patched pool: the 50-bond redeem is priced at 80% of TVL, not at 100, so
    /// the Exploit's `require(bondsOut == 5000)` fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usd usd = e.usd();
        Pool pool = e.pool();
        assertEq(pool.getRedeemAmount(0, 50), 4400, "setup: fair 50-bond redeem");

        vm.expectRevert(bytes("manipulated bond payout"));
        e.run();

        // Nothing moved: the pool keeps its 11000 and Bob keeps his 50 bonds and 220 cash.
        assertEq(usd.balanceOf(address(e)), 220, "Bob's cash unchanged");
        assertEq(usd.balanceOf(address(pool)), 11000, "pool balance intact");
        assertEq(pool.tvl(), 11000, "tvl intact");
        assertEq(pool.bondSupply(), 100, "no bonds redeemed");
        assertEq(pool.levSupply(), 100, "no leverage bought");
        assertEq(e.bondsOut(), 0, "no bond payout recorded");
    }

    /// The same three calls, run to the end on the patched pool: after the leverage buy the
    /// current collateral level is 112.2%, under the line, so the 50 bonds pay 80% of TVL
    /// (4488) instead of the target price (5000). The 490 excess is gone.
    function test_patched_sameSequencePaysSubThresholdPrice() public {
        SameSequence s = new SameSequence();
        (uint256 fair, uint256 bondsOut, uint256 levOut, uint256 cash) = s.run();
        console.log("fair quote      ", fair);
        console.log("bonds paid      ", bondsOut);
        console.log("leverage sold   ", levOut);
        console.log("net cash        ", cash);

        assertEq(fair, 4400, "fair quote");
        assertEq(bondsOut, 4488, "50 bonds at 80% of the 11220 TVL, not 5000");
        assertLt(bondsOut, 5000, "target price not paid");
        assertEq(levOut, 150, "leverage sold back");
        assertEq(cash, 4418, "net cash");
        assertEq(cash - fair, 18, "excess over the fair redemption: 18, not 490");
    }

    /// Honest users: a bond holder redeems at the sub-threshold price, a pool that really is over
    /// 120% still pays the target price of 100, and leverage holders can buy and redeem.
    function test_patched_redeemsStillPriceBothBranches() public {
        Usd usd = new Usd();
        Pool pool = new Pool(usd);
        usd.mint(address(this), 11000 + 56);
        usd.approve(address(pool), type(uint256).max);
        pool.init(11000, 100, 100, address(this));

        // Current level 110%: 80% of TVL over the bond supply, 88 each.
        assertEq(pool.redeem(0, 50), 4400, "sub-threshold bond redeem");
        assertEq(pool.tvl(), 6600, "tvl after bond redeem");

        // Current level is now 132%: the pool is over the line, bonds pay the target price.
        assertEq(pool.redeem(0, 10), 1000, "above-threshold bond redeem at 100");
        assertEq(pool.tvl(), 5600, "tvl after second redeem");
        assertEq(pool.bondSupply(), 40, "bond supply");

        // Leverage: buy 5 at 20% of TVL over levSupply (11.2 each), redeem them above the line.
        pool.buyLeverage(5);
        assertEq(pool.tvl(), 5656, "tvl after leverage buy");
        assertEq(pool.redeem(1, 5), 75, "leverage redeem above the line: (5656 - 4000) / 105 = 15 each");
        assertEq(usd.balanceOf(address(this)), 4400 + 1000 + 75, "user cash");
    }
}
