// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the DAI skip in
// USSDRebalancer.SellUSSDBuyCollateral uses `&&` instead of `||`, as the Sherlock
// finding recommends. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/19131-h-2-ussdrebalancersolsellussdbuycollateral-the-check-of-whet.sol";

// Patch verification for finding 19131 (USSD SellUSSDBuyCollateral DAI check uses OR).
// The control (the DAI slice is sold on the original code) is the PoC's own test,
// test/19131-h-2-ussdrebalancersolsellussdbuycollateral-the-check-of-whet_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19131PatchTest is Test {
    /// Same run, patched rebalancer: DAI is skipped, so nothing is sold along DAI's
    /// pathbuy and the exploit's check that 1000 DAI was sold off reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Stack s = e.stack();

        vm.expectRevert(bytes("sold off"));
        e.run();

        // The run was rolled back: no DAI reached the sink.
        assertEq(s.ussd().wronglySold(), 0, "nothing sold on the DAI path");
        assertEq(s.dai().balanceOf(address(s.sink())), 0, "sink holds no DAI");

        // The same rebalance outside the exploit's assertions: the DAI slice stays.
        s.go();
        assertEq(s.rebalancer().lastDaiBought(), 2000e18, "same 2000 DAI bought");
        assertEq(s.rebalancer().portionsFinal(), 2, "same two underweight collaterals");
        assertEq(s.ussd().wronglySold(), 0, "DAI pathbuy skipped");
        assertEq(s.dai().balanceOf(address(s.sink())), 0, "sink still empty");
        assertEq(s.dai().balanceOf(address(s.ussd())), 1000e18, "treasury keeps 1000 DAI");
        assertEq(s.coll().balanceOf(address(s.ussd())), 1000e18, "COLL bought with the other slice");
        console2.log("patched: treasury DAI", s.dai().balanceOf(address(s.ussd())));
        console2.log("patched: treasury COLL", s.coll().balanceOf(address(s.ussd())));
    }

    /// The patched check skips DAI whichever side of the pool it sits on, and still
    /// buys the non-pool collateral. Pool order reversed: DAI is token0, USSD token1,
    /// so the first leg takes the `else` branch.
    function test_patched_reversedPoolStillBuysNonPoolCollateral() public {
        MockToken dai = new MockToken("Dai", "DAI", 18);
        MockToken coll = new MockToken("Collateral", "COLL", 18);
        USSDToken ussd = new USSDToken();
        UniPool pool = new UniPool(address(dai), address(ussd));
        OneDollarOracle oracle = new OneDollarOracle();
        DaiPathSink sink = new DaiPathSink();
        // corrected = false: the patched (formerly vulnerable) branch is the one that runs.
        USSDRebalancer rebalancer = new USSDRebalancer(address(ussd), address(pool), address(dai), false);
        ussd.configure(address(rebalancer), address(dai), address(coll), address(pool), address(sink), address(oracle));
        ussd.mint(address(ussd), 2000e18);
        dai.mint(address(pool), 5000e18);

        rebalancer.SellUSSDBuyCollateral();

        assertEq(rebalancer.lastDaiBought(), 2000e18, "2000 USSD sold for 2000 DAI");
        assertEq(rebalancer.portionsFinal(), 2, "DAI and COLL underweight");
        assertEq(ussd.wronglySold(), 0, "DAI (token0) skipped");
        assertEq(dai.balanceOf(address(sink)), 0, "sink empty");
        assertEq(dai.balanceOf(address(ussd)), 1000e18, "treasury keeps its DAI slice");
        assertEq(coll.balanceOf(address(ussd)), 1000e18, "non-pool collateral bought");
        assertEq(ussd.balanceOf(address(ussd)), 0, "treasury USSD sold");
    }
}
