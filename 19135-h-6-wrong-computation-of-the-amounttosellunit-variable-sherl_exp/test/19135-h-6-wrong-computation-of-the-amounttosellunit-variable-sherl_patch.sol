// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the audited branch of
// USSDRebalancer.BuyUSSDSellCollateral computes amountToSellUnits as
// balance * amountToBuyLeftUSD / collateralval. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/19135-h-6-wrong-computation-of-the-amounttosellunit-variable-sherl.sol";

// Patch verification for finding 19135 (USSD amountToSellUnits truncates the partial sell to 0).
// The control (the bug on the original code) is the PoC's own test,
// test/19135-h-6-wrong-computation-of-the-amounttosellunit-variable-sherl_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19135PatchTest is Test {
    /// Same run, patched rebalancer: the partial sell is no longer 0, so the run's
    /// require(sold == 0) reverts. Replaying the same call on the same state sells the
    /// fair 250e18 COLL and raises 250e18 DAI.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Stack s = e.stack();
        USSDRebalancer r = s.rebalancer();
        address ussd = address(s.ussd());
        assertEq(s.coll().balanceOf(ussd), 1000e18, "setup: 1000 COLL in treasury");
        assertFalse(r.corrected(), "setup: the audited branch runs");

        vm.expectRevert(bytes("buggy sold"));
        e.run();

        // The same peg-down leg on the same state now sells the fair size.
        s.go(250e6);
        assertEq(r.soldUnits(), 250e18, "amountToSellUnits is the fair 250e18");
        assertEq(r.soldUnits(), r.quoteFair(1000e18, 250e18, 1000e18), "equals quoteFair");
        assertEq(r.daiRaised(), 250e18, "250e18 DAI raised");
        assertEq(s.coll().balanceOf(ussd), 750e18, "250e18 COLL sold, 750e18 left");
        assertEq(s.dai().balanceOf(ussd), 250e18, "treasury received 250e18 DAI");
    }

    /// The patched branch sells the USD fraction of the balance for any partial request
    /// and matches the PoC's corrected reference branch exactly.
    function test_patched_partialSellScalesWithRequest() public {
        uint256[4] memory requests = [uint256(1e6), 100e6, 333_333_333, 999_999_999];
        for (uint256 k = 0; k < requests.length; k++) {
            Stack patched = new Stack(false);
            Stack refStack = new Stack(true);
            patched.go(requests[k]);
            refStack.go(requests[k]);

            uint256 expected = 1000e18 * (requests[k] * 1e12) / 1000e18;
            assertEq(patched.rebalancer().soldUnits(), expected, "sold = USD fraction of balance");
            assertEq(patched.rebalancer().soldUnits(), refStack.rebalancer().soldUnits(), "matches reference");
            assertEq(patched.rebalancer().daiRaised(), expected, "DAI raised 1:1");
            assertEq(patched.coll().balanceOf(address(patched.ussd())), 1000e18 - expected, "COLL left");
        }
    }
}
