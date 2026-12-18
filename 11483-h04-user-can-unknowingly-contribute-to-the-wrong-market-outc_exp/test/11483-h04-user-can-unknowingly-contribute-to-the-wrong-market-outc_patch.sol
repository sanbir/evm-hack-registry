// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Market.disavowCrowdsourcers
// also sets preemptiveDisputeCrowdsourcer to zero, the fix Augur shipped in PR #5564
// (commit 6ee5001 "disavow the preemptive crowdsourcer correctly"). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/11483-h04-user-can-unknowingly-contribute-to-the-wrong-market-outc.sol";

// Patch verification for finding 11483 (stale preemptive crowdsourcer after disavow).
// The control (the contribution lands on outcome A on the original code) is the PoC's
// own test, test/11483-h04-user-can-unknowingly-contribute-to-the-wrong-market-outc_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding11483PatchTest is Test {
    uint256 internal constant N = 1000 ether;

    /// Same run, patched Market: disavow clears the preemptive crowdsourcer, so the
    /// exploit's check that it is still the outcome A contract fails and no REP moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Rep rep = e.rep();
        Market market = e.attackMarket();

        vm.expectRevert(bytes("stale"));
        e.run();

        // The run was rolled back: outcome A got nothing, the user still holds 2N.
        assertEq(rep.balanceOf(address(e.preemptiveA())), 0, "outcome A got no REP");
        assertEq(e.preemptiveA().stake(), 0, "outcome A stake untouched");
        assertEq(rep.balanceOf(address(e.user())), 2 * N, "user keeps 2N");
        assertEq(market.lastAmount(), 0, "nothing contributed");

        // The disavow step on its own, patched: the stale slot is gone, so the
        // user's B contribution is credited to a new crowdsourcer for outcome B.
        address user = address(e.user());
        vm.prank(user);
        rep.approve(address(market), N);
        market.disavowCrowdsourcers();
        assertEq(address(market.preemptiveDisputeCrowdsourcer()), address(0), "cleared by disavow");
        uint256[] memory numsB = e.numsB();
        vm.prank(user);
        address credited = market.contributeToTentative(numsB, N);
        assertEq(Crowdsourcer(credited).payoutHash(), e.hashB(), "credited outcome B");
        assertEq(market.lastHash(), e.hashB(), "lastHash is B");
        assertEq(rep.balanceOf(credited), N, "B crowdsourcer holds N");
        assertEq(rep.balanceOf(address(e.preemptiveA())), 0, "A still holds 0");
        console2.log("patched: REP credited to outcome B");
        console2.log(rep.balanceOf(credited));
    }

    /// The preemptive crowdsourcer still works: without a fork disavow, contributions
    /// to the tentative outcome pool in the existing preemptive crowdsourcer; after a
    /// disavow, a fresh one is created for the new tentative outcome and reused.
    function test_patched_preemptiveCrowdsourcerStillPools() public {
        (uint256[] memory numsA, uint256[] memory numsB) = _nums();
        bytes32 hashA = keccak256(abi.encode(numsA));
        bytes32 hashB = keccak256(abi.encode(numsB));

        Rep rep = new Rep();
        Market market = new Market(address(rep));
        Crowdsourcer initialB = new Crowdsourcer(hashB, numsB);
        Crowdsourcer tentativeA = new Crowdsourcer(hashA, numsA);
        Crowdsourcer preemptiveA = new Crowdsourcer(hashA, numsA);
        market.configure(initialB, tentativeA, preemptiveA);
        rep.mint(address(this), 4 * N);
        rep.approve(address(market), 4 * N);

        // No disavow: outcome A is tentative and the preemptive crowdsourcer is used.
        address first = market.contributeToTentative(numsA, N);
        assertEq(first, address(preemptiveA), "pools in the preemptive crowdsourcer");
        assertEq(rep.balanceOf(address(preemptiveA)), N, "A holds N");

        // Paying for the wrong outcome is still rejected.
        vm.expectRevert(bytes("not tentative"));
        market.contributeToTentative(numsB, N);

        // Disavow: outcome B is tentative, a new B crowdsourcer becomes the preemptive one.
        market.disavowCrowdsourcers();
        address second = market.contributeToTentative(numsB, N);
        assertTrue(second != address(preemptiveA), "new crowdsourcer");
        assertEq(Crowdsourcer(second).payoutHash(), hashB, "for outcome B");
        assertEq(address(market.preemptiveDisputeCrowdsourcer()), second, "is the new preemptive");

        // A later contribution for B pools in the same crowdsourcer.
        address third = market.contributeToTentative(numsB, N);
        assertEq(third, second, "same B crowdsourcer");
        assertEq(rep.balanceOf(second), 2 * N, "B holds 2N");
        assertEq(Crowdsourcer(second).stake(), 2 * N, "B stake 2N");
        assertEq(rep.balanceOf(address(preemptiveA)), N, "A keeps only its own N");
    }

    function _nums() internal pure returns (uint256[] memory a, uint256[] memory b) {
        a = new uint256[](2);
        b = new uint256[](2);
        a[1] = 1;
        b[0] = 1;
    }
}
