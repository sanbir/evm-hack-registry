// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): killGauge saves the
// pool weight, subtracts that saved value from the epoch total, and stores 0
// back into weightsPerEpoch, as Code4rena H-01 recommends. Everything else is
// the vulnerable file, including the Exploit and the run it performs.
import {Exploit, Token, Voter, Minter, Gauge} from "../patch/src/test/41460-h-01-killgauge-will-lead-to-wrong-calculation-of-emission-co.sol";

// Patch verification for finding 41460 (killGauge leaves the pool weight in place).
// The control (the mis-payment happens on the original code) is the PoC's own test,
// test/41460-h-01-killgauge-will-lead-to-wrong-calculation-of-emission-co_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41460PatchTest is Test {
    uint256 internal constant WEIGHT = 500 ether;
    uint256 internal constant EMISSION = 80 ether;
    uint256 internal constant FAIR = 26666666666666666500;

    /// Same run, patched voter: the killed pool's weight is 0, so the exploit's
    /// check that it is still 500 reverts and no gauge is paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.asset().balanceOf(address(e.minter())), EMISSION, "seed");
        assertEq(e.voter().weightsPerEpoch(e.voter().WEEK(), e.poolB()), WEIGHT, "seeded weight");

        vm.expectRevert(bytes("killed pool weight remains"));
        e.run();

        // The run was rolled back: the kill, the notify, and both 40 FNX payments.
        assertEq(e.firstGauge().paid(), 0, "first gauge unpaid");
        assertEq(e.killedGauge().paid(), 0, "killed gauge unpaid");
        assertEq(e.lastGauge().paid(), 0, "last gauge unpaid");
        assertEq(e.asset().balanceOf(address(e.minter())), EMISSION, "minter keeps 80");
        assertEq(e.asset().balanceOf(address(e.voter())), 0, "voter holds nothing");
        assertEq(e.voter().totalWeightsPerEpoch(e.voter().WEEK()), 1500 ether, "epoch total restored");
        assertEq(e.voter().weightsPerEpoch(e.voter().WEEK(), e.poolB()), WEIGHT, "kill rolled back");
        console2.log("patched run reverted; minter still holds");
        console2.log(e.asset().balanceOf(address(e.minter())));
    }

    /// Honest killGauge: the two live gauges share the fixed 80 FNX, the killed
    /// gauge is paid 0, and nothing is returned to the minter.
    function test_patched_killedGaugeIsNotPriced() public {
        (Token asset, Voter voter, Minter minter, Gauge a, Gauge b, Gauge c) = _world();

        voter.killGauge(address(b));
        assertEq(voter.totalWeightsPerEpoch(voter.WEEK()), 1000 ether, "epoch total");
        assertEq(voter.weightsPerEpoch(voter.WEEK(), address(uint160(2))), 0, "killed weight cleared");
        assertEq(voter.weightsPerEpoch(voter.WEEK(), address(uint160(1))), WEIGHT, "first weight");
        assertEq(voter.weightsPerEpoch(voter.WEEK(), address(uint160(3))), WEIGHT, "last weight");

        voter.rollEpoch();
        minter.notify(voter, asset, EMISSION);
        voter.distributeOne(address(a));
        voter.distributeOne(address(b));
        voter.distributeOne(address(c));

        assertEq(a.paid(), 40 ether, "first live gauge");
        assertEq(b.paid(), 0, "killed gauge");
        assertEq(c.paid(), 40 ether, "last live gauge");
        assertEq(asset.balanceOf(address(a)), 40 ether, "first tokens");
        assertEq(asset.balanceOf(address(b)), 0, "killed tokens");
        assertEq(asset.balanceOf(address(c)), 40 ether, "last tokens");
        assertEq(asset.balanceOf(address(minter)), 0, "nothing returned");
        assertEq(asset.balanceOf(address(voter)), 0, "voter empty");
        console2.log("patched kill pays first and last");
        console2.log(a.paid());
        console2.log(c.paid());
    }

    /// Without a kill, the patched voter still pays each of the three gauges the
    /// same fair share the original code pays.
    function test_patched_liveGaugesStillShareFairly() public {
        (Token asset, Voter voter, Minter minter, Gauge a, Gauge b, Gauge c) = _world();

        voter.rollEpoch();
        minter.notify(voter, asset, EMISSION);
        voter.distributeOne(address(a));
        voter.distributeOne(address(b));
        voter.distributeOne(address(c));

        assertEq(a.paid(), FAIR, "a fair");
        assertEq(b.paid(), FAIR, "b fair");
        assertEq(c.paid(), FAIR, "c fair");
        assertEq(asset.balanceOf(address(minter)), 0, "minter paid out");
        // 80e18 is not divisible by 1500e18 * 1e18; 500 wei stays on the voter.
        assertEq(asset.balanceOf(address(voter)), 500, "rounding dust");
        console2.log("patched fair share");
        console2.log(a.paid());
    }

    function _world() internal returns (Token asset, Voter voter, Minter minter, Gauge a, Gauge b, Gauge c) {
        asset = new Token("FNX");
        voter = new Voter(asset, address(this));
        minter = new Minter();
        voter.setMinter(address(minter));
        a = new Gauge(asset, address(voter));
        b = new Gauge(asset, address(voter));
        c = new Gauge(asset, address(voter));
        voter.seed(address(a), address(uint160(1)), WEIGHT);
        voter.seed(address(b), address(uint160(2)), WEIGHT);
        voter.seed(address(c), address(uint160(3)), WEIGHT);
        asset.mint(address(minter), EMISSION);
    }
}
