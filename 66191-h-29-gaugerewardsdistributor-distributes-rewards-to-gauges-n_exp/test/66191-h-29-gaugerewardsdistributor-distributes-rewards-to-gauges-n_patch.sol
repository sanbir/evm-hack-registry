// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): distributeRewards() skips
// gauges whose gaugeRewardTokens[gauge][token] flag is false and splits the balance
// only across the registered ones, as Pashov's H-29 recommends. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import {Exploit, Token, Gauge, GaugeController, GaugeRewardsDistributor} from
    "../patch/src/test/66191-h-29-gaugerewardsdistributor-distributes-rewards-to-gauges-n.sol";

// Patch verification for finding 66191 (H-29, rewards sent to unregistered gauges).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66191-h-29-gaugerewardsdistributor-distributes-rewards-to-gauges-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66191PatchTest is Test {
    address constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched distributor. The Exploit's own check that it diverted
    /// 50 RWA fails, so run() reverts. The same steps replayed without that check show
    /// the harm is gone: the stranger claims 0 and the registered gauge gets all 100.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("half diverted"));
        e.run();
        assertEq(e.reward().balanceOf(SINK), 0, "nothing reached the sink");

        // Replay run() step by step (all calls are permissionless) and inspect the result.
        Token reward = e.reward();
        Token staking = e.staking();
        Gauge registered = e.registered();
        Gauge stranger = e.stranger();
        GaugeRewardsDistributor distributor = e.distributor();
        e.controller().add(address(stranger));
        e.controller().add(address(registered));
        distributor.addGaugeRewardToken(address(registered));
        staking.mint(address(this), 1e18);
        staking.approve(address(stranger), 1e18);
        stranger.stake(1e18);
        reward.mint(address(distributor), 100e18);

        distributor.distributeRewards();
        uint256 claimed = stranger.claim(reward);

        assertEq(claimed, 0, "unregistered gauge staker claims nothing");
        assertEq(reward.balanceOf(address(stranger)), 0, "unregistered gauge received nothing");
        assertEq(reward.balanceOf(address(registered)), 100e18, "registered gauge received all 100");
        assertEq(reward.balanceOf(address(distributor)), 0, "nothing stranded in the distributor");
        assertEq(distributor.activeCycleGauges(address(reward), 0), address(registered), "only registered in cycle");
        vm.expectRevert();
        distributor.activeCycleGauges(address(reward), 1);
    }

    /// Honest flow: every registered gauge gets an equal share, a staker of a
    /// registered gauge claims it, and a gauge registered later is paid next cycle.
    function test_patched_registeredGaugesShareTheBalance() public {
        Token reward = new Token();
        Token staking = new Token();
        Gauge a = new Gauge(staking);
        Gauge b = new Gauge(staking);
        Gauge c = new Gauge(staking);
        GaugeController controller = new GaugeController();
        GaugeRewardsDistributor distributor = new GaugeRewardsDistributor(reward, controller);
        controller.add(address(a));
        controller.add(address(b));
        controller.add(address(c));
        distributor.addGaugeRewardToken(address(a));
        distributor.addGaugeRewardToken(address(c));

        staking.mint(address(this), 1e18);
        staking.approve(address(a), 1e18);
        a.stake(1e18);

        reward.mint(address(distributor), 90e18);
        distributor.distributeRewards();
        assertEq(reward.balanceOf(address(a)), 45e18, "gauge a: half");
        assertEq(reward.balanceOf(address(b)), 0, "gauge b: not registered");
        assertEq(reward.balanceOf(address(c)), 45e18, "gauge c: half");
        assertEq(a.claim(reward), 45e18, "staker of a claims its share");
        assertEq(reward.balanceOf(address(this)), 45e18, "claimed RWA arrives");

        // b opts in; the next cycle splits across all three registered gauges.
        distributor.addGaugeRewardToken(address(b));
        reward.mint(address(distributor), 90e18);
        distributor.distributeRewards();
        assertEq(reward.balanceOf(address(a)), 30e18, "gauge a: a third");
        assertEq(reward.balanceOf(address(b)), 30e18, "gauge b: a third");
        assertEq(reward.balanceOf(address(c)), 75e18, "gauge c: 45 + 30");
        assertEq(reward.balanceOf(address(distributor)), 0, "fully distributed");
    }
}
