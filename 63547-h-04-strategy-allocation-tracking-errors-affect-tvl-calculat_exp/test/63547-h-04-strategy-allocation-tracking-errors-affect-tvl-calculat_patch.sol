// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ElytraAssetVault.getTotalAssetTVL
// sums the live IElytraStrategy.balanceOf(asset) of every strategy the asset was allocated
// to, instead of the static assetsAllocatedToStrategies tracker (the audit's Option A).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import {Exploit, ElytraAssetVault, ElytraStrategy, USDC, MarkerToken} from
    "../patch/src/test/63547-h-04-strategy-allocation-tracking-errors-affect-tvl-calculat.sol";

// Patch verification for finding 63547 (Elytra H-04). The control (the TVL gap on the
// original code) is the PoC's own test,
// test/63547-h-04-strategy-allocation-tracking-errors-affect-tvl-calculat_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63547PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched vault: allocate 100, +20 yield, deallocate 60. getTotalAssetTVL
    /// now reports 120 (pool 60 + strategy 60), so the run's check that it got the short
    /// 100 reverts and no TVL gap is marked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        USDC usdc = e.usdc();
        ElytraAssetVault vault = e.vuln();
        ElytraStrategy strategy = e.strategy();
        MarkerToken marker = e.marker();

        vm.expectRevert(bytes("unexpected reported TVL"));
        e.run();

        // The run was rolled back: no gap marked at the sink.
        assertEq(marker.balanceOf(SINK), 0, "no TVL gap marked");
        assertEq(e.tvlGap(), 0, "no gap recorded");

        // Replay the same steps here: reported TVL equals real holdings at every step.
        usdc.mint(address(vault), 100e6);
        vault.allocateToStrategy(address(usdc), address(strategy), 100e6);
        assertEq(vault.getTotalAssetTVL(address(usdc)), 100e6, "after allocate");
        usdc.mint(address(strategy), 20e6);
        assertEq(vault.getTotalAssetTVL(address(usdc)), 120e6, "yield visible before deallocation");
        vault.deallocateFromStrategy(address(usdc), address(strategy), 60e6);

        uint256 reported = vault.getTotalAssetTVL(address(usdc));
        uint256 actual = usdc.balanceOf(address(vault)) + strategy.balanceOf(address(usdc));
        emit log_named_uint("patched reported TVL", reported);
        emit log_named_uint("actual holdings", actual);
        assertEq(usdc.balanceOf(address(vault)), 60e6, "pool 60");
        assertEq(strategy.balanceOf(address(usdc)), 60e6, "strategy 60");
        assertEq(reported, 120e6, "reported TVL 120");
        assertEq(reported, actual, "no gap");
    }

    /// The patched vault still allocates and deallocates, counts several strategies once
    /// each, and reflects yield and losses (slashing) without any withdrawal.
    function test_patched_tvlTracksStrategyBalances() public {
        USDC usdc = new USDC();
        ElytraAssetVault vault = new ElytraAssetVault();
        ElytraStrategy s1 = new ElytraStrategy();
        ElytraStrategy s2 = new ElytraStrategy();
        address asset = address(usdc);

        usdc.mint(address(vault), 300e6);
        assertEq(vault.getTotalAssetTVL(asset), 300e6, "idle pool");

        // Allocate to two strategies, one of them twice: TVL is unchanged, nothing double-counted.
        vault.allocateToStrategy(asset, address(s1), 100e6);
        vault.allocateToStrategy(asset, address(s1), 50e6);
        vault.allocateToStrategy(asset, address(s2), 100e6);
        assertEq(usdc.balanceOf(address(s1)), 150e6, "s1 funded");
        assertEq(usdc.balanceOf(address(s2)), 100e6, "s2 funded");
        assertEq(vault.assetsAllocatedToStrategies(asset), 250e6, "principal tracker kept");
        assertEq(vault.getTotalAssetTVL(asset), 300e6, "allocation moves value, does not create it");

        // Yield in s1 shows up immediately.
        usdc.mint(address(s1), 30e6);
        assertEq(vault.getTotalAssetTVL(asset), 330e6, "yield counted");

        // A loss (slashing) in s2 shows up without any withdrawal.
        vm.prank(address(s2));
        usdc.transfer(address(0xdead), 40e6);
        assertEq(vault.getTotalAssetTVL(asset), 290e6, "loss counted");

        // Deallocating moves tokens back to the pool; TVL stays equal to real holdings.
        vault.deallocateFromStrategy(asset, address(s1), 180e6);
        vault.deallocateFromStrategy(asset, address(s2), 60e6);
        assertEq(usdc.balanceOf(address(vault)), 50e6 + 180e6 + 60e6, "pool got everything back");
        assertEq(usdc.balanceOf(address(s1)), 0, "s1 empty");
        assertEq(usdc.balanceOf(address(s2)), 0, "s2 empty");
        assertEq(vault.getTotalAssetTVL(asset), 290e6, "TVL = pool after full exit");
    }
}
