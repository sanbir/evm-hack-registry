// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Distributor.distributeRewards()
// copies an active gauge into the cycle only when gaugeRewardTokens[gauge][token] is set,
// the guard the Pashov review recommends. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import {Exploit, ERC20, Gauge, Controller, Distributor} from
    "../patch/src/test/66370-h-29-gaugerewardsdistributor-distributes-rewards-to-gauges-n.sol";

// Patch verification for finding 66370 (GaugeRewardsDistributor pays unregistered gauges).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66370-h-29-gaugerewardsdistributor-distributes-rewards-to-gauges-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66370PatchTest is Test {
    /// Same attack, patched distributor: the unregistered gauge is left out of the cycle,
    /// so the registered gauge receives all 100 RAAC and the attacker's gauge receives none.
    /// The Exploit's own `require(... == 50 ether)` then reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 token = e.token();
        Distributor dist = e.dist();
        assertEq(token.balanceOf(address(dist)), 100 ether, "setup: distributor holds 100");
        assertFalse(dist.gaugeRewardTokens(address(e.gaugeB()), address(token)), "setup: B not registered");

        vm.expectRevert(bytes("attacker gauge took 50"));
        e.run();

        // The revert rolled the call back; replay the distribution alone to show where the
        // tokens go on the patched code: all 100 to the registered gauge, 0 to B.
        dist.distributeRewards();
        e.gaugeB().claim();
        assertEq(token.balanceOf(address(e)), 0, "attacker gauge paid nothing");
        assertEq(token.balanceOf(address(e.gaugeA())), 100 ether, "registered gauge gets all 100");
        assertEq(token.balanceOf(address(e.gaugeB())), 0, "unregistered gauge holds nothing");
        assertEq(dist.unregisteredPaid(), 0, "no unregistered payout");
        assertEq(dist.activeCycleGauges(), 1, "only A joined the cycle");
    }

    /// Honest flow: two registered gauges split the balance evenly, an unregistered active
    /// gauge is skipped, and the registered gauge's staker can claim its share.
    function test_patched_registeredGaugesShareRewards() public {
        ERC20 token = new ERC20();
        Gauge a = new Gauge(token, address(0xA11CE));
        Gauge b = new Gauge(token, address(0xB0B));
        Gauge c = new Gauge(token, address(0xC0C));
        Controller ctl = new Controller();
        // fixedMode = false: the patched distributor ignores the flag and always filters.
        Distributor d = new Distributor(token, ctl, false);
        ctl.add(address(a));
        ctl.add(address(b));
        ctl.add(address(c));
        d.addGaugeRewardToken(address(a));
        d.addGaugeRewardToken(address(c));
        token.mint(address(d), 100 ether);

        d.distributeRewards();
        assertEq(d.activeCycleGauges(), 2, "A and C in the cycle");
        assertEq(token.balanceOf(address(a)), 50 ether, "A share");
        assertEq(token.balanceOf(address(c)), 50 ether, "C share");
        assertEq(token.balanceOf(address(b)), 0, "B skipped");
        assertEq(a.credited(), 50 ether, "A credited");
        assertEq(d.unregisteredPaid(), 0, "no unregistered payout");

        a.claim();
        assertEq(token.balanceOf(address(0xA11CE)), 50 ether, "A staker claims 50");
    }
}
