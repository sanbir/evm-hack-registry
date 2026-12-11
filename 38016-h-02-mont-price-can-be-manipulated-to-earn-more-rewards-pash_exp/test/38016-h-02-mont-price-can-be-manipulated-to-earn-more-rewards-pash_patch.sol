// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SpotPool keeps a Uniswap-style
// TWAP oracle (each trade first records the price that held before it) and
// MontRewardManager.transferPlayerRewards prices MONT with pool.consult(1 ether), the
// time-weighted average, instead of the spot quoteExactInputSingle. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/38016-h-02-mont-price-can-be-manipulated-to-earn-more-rewards-pash.sol";

// Patch verification for finding 38016 (Dumont H-02, MONT spot price inflates rewards).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38016-h-02-mont-price-can-be-manipulated-to-earn-more-rewards-pash_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38016PatchTest is Test {
    /// Same attack, patched code: the 9000 MONT dump still moves the spot quote to 1e4,
    /// but the reward reads the TWAP (1e6), so the 10 USDT house fee pays the fair 8 MONT.
    /// The exploit's own check that it got 800 MONT then reverts the whole run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Erc20 mont = e.mont();
        MontRewardManager mgr = e.mgr();
        Player player = e.player();
        SpotPool pool = e.pool();

        vm.expectRevert(bytes("inflated reward"));
        e.run();

        // The run was rolled back: the manager keeps its 800 MONT, the player its 9000.
        assertEq(mont.balanceOf(address(mgr)), 800 ether, "manager keeps its MONT");
        assertEq(mont.balanceOf(address(player)), 9000 ether, "player has no extra MONT");
        assertEq(mgr.lastReward(), 0, "no reward booked");

        // The same sandwich, step by step: the dump moves the spot quote, not the TWAP.
        vm.startPrank(address(player));
        mont.approve(address(pool), type(uint256).max);
        e.usdt().approve(address(pool), type(uint256).max);
        pool.sellMont(9000 ether);
        vm.stopPrank();
        assertEq(pool.quoteExactInputSingle(address(mont), address(0), 3000, 1 ether, 0), 1e4, "spot dumped to 1e4");
        assertEq(pool.consult(1 ether), 1e6, "TWAP still 1e6");
        uint256 reward = mgr.transferPlayerRewards(address(player), 10e6);
        assertEq(reward, 8 ether, "fair 8 MONT, not 800");
        console2.log("patched reward (MONT wei) after the dump", reward);
    }

    /// The patched pool and manager still work for honest users: rewards pay the fair
    /// amount, claims transfer it, and a price move that persists for the TWAP window is
    /// reflected in later rewards.
    function test_patched_rewardsFollowSustainedPrice() public {
        // Absolute timestamps: under via-IR, block.timestamp can be cached across vm.warp.
        uint256 T0 = 1_000_000;
        vm.warp(T0);
        Erc20 mont = new Erc20("MONT", 18);
        Erc20 usdt = new Erc20("USDT", 6);
        SpotPool pool = new SpotPool(mont, usdt);
        MontRewardManager mgr = new MontRewardManager(mont, pool);
        mont.mint(address(pool), 1000 ether);
        usdt.mint(address(pool), 1000e6);
        mont.mint(address(mgr), 1000 ether);
        address alice = makeAddr("alice");

        // Fair price 1e6: a 10 USDT house fee pays 8 MONT, and claim pays it out.
        assertEq(mgr.transferPlayerRewards(alice, 10e6), 8 ether, "reward at 1e6");
        mgr.claim(alice);
        assertEq(mont.balanceOf(alice), 8 ether, "claimed");
        assertEq(mgr.balances(alice), 0, "balance cleared");

        // An honest seller moves the price to 0.25e6 and it stays there.
        mont.mint(address(this), 1000 ether);
        mont.approve(address(pool), type(uint256).max);
        assertEq(pool.sellMont(1000 ether), 500e6, "swap still works");
        assertEq(pool.consult(1 ether), 1e6, "same block: TWAP unchanged");

        // Half a window later the average is still the previous window's 1e6 ...
        vm.warp(T0 + 15 minutes);
        assertEq(pool.consult(1 ether), 1e6, "inside the window");
        // ... and after a full window at 0.25e6 the TWAP follows the real price.
        vm.warp(T0 + 60 minutes);
        assertEq(pool.consult(1 ether), 0.25e6, "TWAP after an hour at 0.25e6");
        assertEq(mgr.transferPlayerRewards(alice, 10e6), 32 ether, "reward at 0.25e6");

        // A trade after a full window closes it (30 min at 1e6), the next window averages 0.25e6,
        // and the accumulator holds both periods.
        Erc20 mont2 = new Erc20("MONT", 18);
        Erc20 usdt2 = new Erc20("USDT", 6);
        SpotPool pool2 = new SpotPool(mont2, usdt2);
        mont2.mint(address(pool2), 1000 ether);
        usdt2.mint(address(pool2), 1000e6);
        mont2.mint(address(this), 1000 ether);
        mont2.approve(address(pool2), type(uint256).max);
        vm.warp(T0 + 90 minutes);
        pool2.sellMont(1000 ether);
        assertEq(pool2.twapPrice(), 1e6, "window closed at 1e6");
        vm.warp(T0 + 120 minutes);
        assertEq(pool2.consult(1 ether), 0.25e6, "new window at 0.25e6");
        assertEq(pool2.cumulativeNow(), 1e6 * 30 minutes + 0.25e6 * 30 minutes, "accumulator");
    }
}
