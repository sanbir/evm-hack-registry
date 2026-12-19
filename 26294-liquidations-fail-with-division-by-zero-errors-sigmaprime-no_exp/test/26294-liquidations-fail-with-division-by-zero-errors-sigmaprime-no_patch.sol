// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BatchLiquidation
// returns true when the repurchase obligation is 0, Sigma Prime TRM-04.
// Everything else is the vulnerable file, including BatchLiquidationFixed,
// the Exploit, and the run it performs.
import "../patch/src/test/26294-liquidations-fail-with-division-by-zero-errors-sigmaprime-no.sol";

// Patch verification for finding 26294 (complete liquidation divides by zero).
// The control (the liquidation reverts on the original code, and the fixed
// control contract pays the 1000) is the PoC's own test,
// test/26294-liquidations-fail-with-division-by-zero-errors-sigmaprime-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding26294PatchTest is Test {
    /// Same run, patched liquidation: the cap check returns, the seize completes,
    /// and the run's require that the call failed reverts the whole run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.servicer().getBorrowerRepurchaseObligation(e.borrower()), 500 ether, "setup debt");
        assertEq(e.coll().balanceOf(address(e.locker())), 0, "setup locker empty");

        vm.expectRevert(bytes("liquidation reverts"));
        e.run();

        // The run rolled back. The 1000 was not left stuck, and the debt is the
        // constructor value (the cover inside the reverted run did not stick).
        assertEq(e.coll().balanceOf(address(e.locker())), 0, "locker not stuck");
        assertEq(e.coll().balanceOf(address(e)), 0, "liquidator empty after rollback");
        assertEq(e.servicer().getBorrowerRepurchaseObligation(e.borrower()), 500 ether, "debt unchanged");

        // The same contracts now complete the liquidation.
        e.coll().mint(address(e.locker()), 1_000 ether);
        e.liquidations().batchLiquidation();
        assertEq(e.coll().balanceOf(address(e)), 1_000 ether, "liquidator received 1000");
        assertEq(e.coll().balanceOf(address(e.locker())), 0, "locker emptied");
        assertEq(e.servicer().getBorrowerRepurchaseObligation(e.borrower()), 0, "debt cleared");
        console2.log("patched liquidation paid");
        console2.log(e.coll().balanceOf(address(e)));
    }

    /// An honest complete liquidation through the patched function pays the
    /// liquidator the full collateral and clears the debt. A follow-up call,
    /// with the obligation already 0, does not divide by zero.
    function test_patched_completeLiquidationPaysCollateral() public {
        MockToken coll = new MockToken();
        Servicer servicer = new Servicer();
        PriceOracle oracle = new PriceOracle();
        Receiver borrower = new Receiver();
        Locker locker = new Locker(address(coll), address(this));
        BatchLiquidation liq = new BatchLiquidation(
            address(servicer), address(oracle), address(locker), address(coll), address(borrower)
        );
        servicer.setObligation(address(borrower), 500 ether);
        coll.mint(address(locker), 1_000 ether);

        liq.batchLiquidation();

        assertEq(coll.balanceOf(address(this)), 1_000 ether, "liquidator received 1000");
        assertEq(coll.balanceOf(address(locker)), 0, "locker empty");
        assertEq(servicer.getBorrowerRepurchaseObligation(address(borrower)), 0, "debt cleared");

        liq.batchLiquidation();
        assertEq(coll.balanceOf(address(this)), 1_000 ether, "second call seizes nothing");
        assertEq(coll.balanceOf(address(locker)), 0, "locker still empty");
        assertEq(servicer.getBorrowerRepurchaseObligation(address(borrower)), 0, "debt still clear");
        console2.log("honest liquidation paid");
        console2.log(coll.balanceOf(address(this)));
    }
}
