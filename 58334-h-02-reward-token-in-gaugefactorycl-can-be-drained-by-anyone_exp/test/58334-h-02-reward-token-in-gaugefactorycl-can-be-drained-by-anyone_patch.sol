// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GaugeFactoryCL.createGauge is
// onlyGaugeManager, the access control Blackhole shipped for this finding (deployed
// GaugeFactoryCL implementation). Everything else is the vulnerable file byte for byte,
// including the Exploit and the attack it runs.
import "../patch/src/test/58334-h-02-reward-token-in-gaugefactorycl-can-be-drained-by-anyone.sol";

// Patch verification for finding 58334 ([H-02] reward token in GaugeFactoryCL can be drained by anyone).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58334-h-02-reward-token-in-gaugefactorycl-can-be-drained-by-anyone_exp.sol.
//
// Run offline: forge test --offline -vv
contract BlackholeGaugeFactoryPatchTest is Test {
    uint256 constant SEED = 1e10;

    /// Same attack, patched factory: the first createGauge call from the attacker reverts
    /// with N_G_M, so no reward leaves the factory and no gauge is created.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 reward = e.reward();
        GaugeFactoryCL factory = e.factory();
        MockAlgebraEternalFarming farming = e.farming();
        assertEq(reward.balanceOf(address(factory)), e.PREFUND(), "setup: factory pre-funded");

        vm.expectRevert(bytes("N_G_M"));
        e.run();

        // The harm did not happen: the reward inventory stays in the factory.
        assertEq(reward.balanceOf(address(factory)), e.PREFUND(), "factory keeps 5e10");
        assertEq(reward.balanceOf(address(farming)), 0, "nothing pulled into farming");
        assertEq(farming.farmsCreated(), 0, "no farm seeded");
        assertEq(factory.gaugeCount(), 0, "no spam gauges");
    }

    /// The factory still works for its legitimate caller: the owner registers the
    /// GaugeManager, which creates a gauge and seeds its farm with 1e10 reward, while
    /// any other caller is still rejected.
    function test_patched_gaugeManagerCanCreateGauge() public {
        MockERC20 reward = new MockERC20();
        MockAlgebraPoolAPIStorage api = new MockAlgebraPoolAPIStorage();
        MockAlgebraEternalFarming farming = new MockAlgebraEternalFarming();
        MockAlgebraPool pool = new MockAlgebraPool(60, address(0xBEEF));
        GaugeFactoryCL factory = new GaugeFactoryCL(address(api), reward); // owner = this test
        reward.mint(address(factory), 5 * SEED);

        address gaugeManager = makeAddr("gaugeManager");
        address stranger = makeAddr("stranger");

        // Only the owner may register the GaugeManager.
        vm.prank(stranger);
        vm.expectRevert(bytes("ERR: GAUGE_ADMIN"));
        factory.setGaugeManager(stranger);
        factory.setGaugeManager(gaugeManager);
        assertEq(factory.gaugeManager(), gaugeManager, "gaugeManager set");

        FarmingParam memory fp = FarmingParam({algebraEternalFarming: address(farming)});

        // The GaugeManager creates a gauge: the farm is seeded with exactly 1e10.
        vm.prank(gaugeManager);
        address gauge = factory.createGauge(
            address(reward), address(0), address(pool), address(0), address(0), address(0), true, fp, address(0)
        );
        assertEq(factory.gaugeCount(), 1, "gauge recorded");
        assertEq(factory.last_gauge(), gauge, "last_gauge");
        assertEq(GaugeCL(gauge).pool(), address(pool), "gauge pool");
        assertEq(reward.balanceOf(address(farming)), SEED, "farm seeded with 1e10");
        assertEq(reward.balanceOf(address(factory)), 4 * SEED, "factory paid one seed");
        assertEq(farming.farmsCreated(), 1, "one farm");

        // Anyone else is still rejected, with the manager set.
        vm.prank(stranger);
        vm.expectRevert(bytes("N_G_M"));
        factory.createGauge(
            address(reward), address(0), address(pool), address(0), address(0), address(0), true, fp, address(0)
        );
        assertEq(reward.balanceOf(address(factory)), 4 * SEED, "no further drain");
    }
}
