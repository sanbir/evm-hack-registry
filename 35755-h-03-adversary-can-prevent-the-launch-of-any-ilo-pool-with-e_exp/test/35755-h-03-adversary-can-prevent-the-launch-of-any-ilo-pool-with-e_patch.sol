// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ILOManager.launch() no
// longer compares a pre-existing pool's spot price with the cached price. It creates
// the launch pool itself, initialized at the cached price, as Krystal's post-audit
// ILO redesign does (KrystalDeFi/ilo-contracts PR #35). Everything else, including
// the mock pool and the Exploit with its attack, is byte-for-byte the vulnerable file.
import "../patch/src/test/35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e.sol";

// Patch verification for finding 35755 (Vultisig H-03, launch DoS via single-sided liquidity).
// The control (launch is permanently blocked on the original code) is the PoC's own test,
// test/35755-h-03-adversary-can-prevent-the-launch-of-any-ilo-pool-with-e_exp.sol.
//
// Run offline: forge test --offline -vv
contract VultisigLaunchDosPatchTest is Test {
    uint160 constant INITIAL_PRICE = 79228162514264337593543950336; // 2^96, price = 1
    uint160 constant MIN_PRICE = 4295128740; // MIN_SQRT_RATIO + 1

    /// Same attack, patched manager: the price manipulation and the single-sided mint
    /// still happen on the pre-launch pool, but launch() succeeds, so the Exploit's own
    /// harm assertion fails and run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockUniV3Pool pool = e.pool();
        ILOManager manager = e.manager();

        vm.expectRevert(bytes("harm not demonstrated: launch unexpectedly succeeded"));
        e.run();
        assertFalse(e.launchPermanentlyBlocked(), "run() reverted: no blocked launch recorded");

        // Replay the attack's state outside the reverting run(): manipulate the
        // pre-launch pool's price and lock it with single-sided liquidity.
        pool.swap(address(this), true, 1, MIN_PRICE, "");
        pool.mint(address(this), -10, 10, 1, "");
        assertEq(pool.sqrtPriceX96(), MIN_PRICE, "attacker moved the pre-launch price");
        assertTrue(pool.blocked(), "swap-back is blocked, as in the vulnerable run");

        // Harm check: the project still launches, and at the price it was set up with.
        manager.launch(address(pool));
        address launched = manager.launchedPool(address(pool));
        assertTrue(launched != address(0), "launch created the pool");
        assertEq(MockUniV3Pool(launched).sqrtPriceX96(), INITIAL_PRICE, "launch pool priced at the cached price");
        assertFalse(MockUniV3Pool(launched).blocked(), "launch pool carries no attacker liquidity");
    }

    /// Honest flow: a project launches after its launch time, the launch pool opens at
    /// the cached price and trades normally; launching before launchTime still reverts.
    function test_patched_launchCreatesPoolAtCachedPrice() public {
        ILOManager manager = new ILOManager();
        address projectKey = address(0xBEEF);
        uint160 price = 2 * INITIAL_PRICE; // price = 4
        manager.initProject(projectKey, price, block.timestamp + 1 days);

        vm.expectRevert(bytes("LT"));
        manager.launch(projectKey);
        assertEq(manager.launchedPool(projectKey), address(0), "nothing launched early");

        vm.warp(block.timestamp + 1 days + 1);
        manager.launch(projectKey);
        MockUniV3Pool launched = MockUniV3Pool(manager.launchedPool(projectKey));
        (uint160 sqrtPriceX96,,,,,,) = launched.slot0();
        assertEq(sqrtPriceX96, price, "launch pool initialized at the cached price");

        // The launched pool is an ordinary pool: it can be traded after launch.
        launched.swap(address(this), true, 1, INITIAL_PRICE, "");
        assertEq(launched.sqrtPriceX96(), INITIAL_PRICE, "post-launch trading works");
    }
}
