// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): claimCOMPAndTransfer
// forwards COMP.balanceOf(address(this)) after claimComp, as Notional V2.1 does.
// Everything else is the vulnerable file, including Exploit.run.
import "../patch/src/test/24655-h-01-treasury-cannot-claim-comp-tokens-comp-tokens-are-stuck.sol";

// Patch verification for finding 24655 (TreasuryAction harvests only the COMP delta).
// The control (the delta harvest leaves 1000 COMP stuck) is the PoC's own test,
// test/24655-h-01-treasury-cannot-claim-comp-tokens-comp-tokens-are-stuck_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding24655PatchTest is Test {
    /// Same run, patched harvest: claimCOMPAndTransfer returns 1000e18, so the
    /// exploit's check that the harvest saw 0 reverts and nothing stays stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("harvest saw a delta"));
        e.run();

        // The run was rolled back. The 1000 COMP is still claimable, not stuck.
        assertEq(e.harvested(), 0, "harvested not recorded");
        assertEq(e.comp().balanceOf(address(e.action())), 0, "nothing stuck");
        assertEq(e.comp().balanceOf(e.TREASURY()), 0, "reverted run paid nothing");
        assertEq(e.comp().balanceOf(address(e.comptroller())), e.STUCK(), "still on the comptroller");

        address[] memory cTokens = new address[](0);
        uint256 got = e.action().claimCOMPAndTransfer(cTokens);
        assertEq(got, e.STUCK(), "full balance forwarded");
        assertEq(e.comp().balanceOf(e.TREASURY()), e.STUCK(), "treasury paid");
        assertEq(e.comp().balanceOf(address(e.action())), 0, "action empty");
        assertEq(e.comp().balanceOf(address(e.comptroller())), 0, "comptroller empty");
        console2.log("patched harvest after reverted run");
        console2.log(got);
    }

    /// An honest harvest pulls unclaimed COMP and forwards it. A pre-claim, and
    /// COMP already held plus a fresh accrual, are swept in the same way.
    function test_patched_harvestForwardsFullBalance() public {
        MiniToken comp = new MiniToken("Compound", "COMP");
        Comptroller comptroller = new Comptroller(address(comp));
        address treasury = address(0xD00D);
        TreasuryAction action = new TreasuryAction(address(comp), address(comptroller), treasury);
        address[] memory none = new address[](0);

        comp.mint(address(comptroller), 1000e18);
        uint256 harvested = action.claimCOMPAndTransfer(none);
        assertEq(harvested, 1000e18, "unclaimed COMP forwarded");
        assertEq(comp.balanceOf(treasury), 1000e18, "treasury paid");
        assertEq(comp.balanceOf(address(action)), 0, "action empty");
        assertEq(comp.balanceOf(address(comptroller)), 0, "comptroller empty");

        assertEq(action.claimCOMPAndTransfer(none), 0, "second harvest is zero");
        assertEq(comp.balanceOf(treasury), 1000e18, "treasury unchanged");

        comp.mint(address(comptroller), 250e18);
        comptroller.claimComp(address(action), none);
        assertEq(comp.balanceOf(address(action)), 250e18, "pre-claimed");
        uint256 preclaimed = action.claimCOMPAndTransfer(none);
        assertEq(preclaimed, 250e18, "pre-claimed balance forwarded");
        assertEq(comp.balanceOf(treasury), 1250e18, "treasury has both harvests");
        assertEq(comp.balanceOf(address(action)), 0, "pre-claim not stuck");

        comp.mint(address(action), 10e18);
        comp.mint(address(comptroller), 40e18);
        uint256 both = action.claimCOMPAndTransfer(none);
        assertEq(both, 50e18, "held plus newly claimed");
        assertEq(comp.balanceOf(treasury), 1300e18, "treasury total");
        assertEq(comp.balanceOf(address(action)), 0, "action empty after combined sweep");
        console2.log("honest harvest");
        console2.log(harvested);
        console2.log("preclaimed sweep");
        console2.log(preclaimed);
        console2.log("held plus new");
        console2.log(both);
    }
}
