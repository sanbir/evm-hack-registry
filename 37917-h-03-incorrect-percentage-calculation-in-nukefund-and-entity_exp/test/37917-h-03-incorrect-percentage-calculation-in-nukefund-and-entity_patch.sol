// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NukeFund and EntityForging
// express taxCut in basis points (BPS = 10_000, default 1000 = 10%), compute the dev's
// cut as (amount * taxCut) / BPS and bound setTaxCut at BPS, the fix TraitForge shipped
// after the audit. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import {
    NukeFund,
    EntityForging,
    Receiver,
    Exploit
} from "../patch/src/test/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity.sol";

// Patch verification for finding 37917 ([H-03] TraitForge taxCut used as a divisor).
// The control (the dev collects 20% on both contracts on the original code) is the PoC's
// own test, test/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity_exp.sol.
//
// Run offline: forge test --offline -vv
contract TaxCutPercentagePatchTest is Test {
    /// Same run, patched contracts: setTaxCut(5) now means 5 bps, the dev's cut is
    /// 0.0005 ETH per 1 ETH instead of 0.2 ETH, so the run's harm check fails and the
    /// whole run is rolled back. Nothing moves to the dev, the fund or the forger.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Receiver devAddr = exploit.devAddr();
        Receiver forger = exploit.forger();
        NukeFund nukeFund = exploit.nukeFund();
        EntityForging entityForging = exploit.entityForging();
        uint256 callerBefore = address(this).balance;

        vm.expectRevert(bytes("no harm: nuke dev share not inflated"));
        exploit.run{value: 2 ether}();

        // The dev did not collect the inflated 0.4 ETH: no fee left the contracts at all.
        assertEq(address(devAddr).balance, 0, "dev collected nothing");
        assertEq(address(forger).balance, 0, "forger balance unchanged");
        assertEq(nukeFund.getFundBalance(), 0, "fund balance unchanged");
        assertEq(address(nukeFund).balance, 0, "NukeFund holds no ETH");
        assertEq(address(this).balance, callerBefore, "caller keeps its 2 ETH");
        // The owner's setTaxCut(5) was rolled back too: the default 10% stands.
        assertEq(nukeFund.taxCut(), 1000, "NukeFund taxCut still 10%");
        assertEq(entityForging.taxCut(), 1000, "EntityForging taxCut still 10%");
    }

    /// Default configuration: 1000 bps = 10% on both contracts, the same split the
    /// original code produced at its default.
    function test_patched_defaultTaxCutTakesTenPercent() public {
        Receiver dev = new Receiver();
        Receiver lister = new Receiver();
        NukeFund fund = new NukeFund(address(dev));
        EntityForging forging = new EntityForging(address(dev));

        (bool ok, ) = address(fund).call{value: 1 ether}("");
        assertTrue(ok, "deposit");
        assertEq(address(dev).balance, 0.1 ether, "NukeFund dev share 10%");
        assertEq(fund.getFundBalance(), 0.9 ether, "fund keeps 90%");

        forging.forgeWithListed{value: 1 ether}(address(lister));
        assertEq(address(dev).balance, 0.2 ether, "EntityForging dev fee 10%");
        assertEq(address(lister).balance, 0.9 ether, "lister gets 90%");
    }

    /// Re-tuning works as a percentage: 500 bps is 5% on both contracts, the cut the
    /// PoC's owner intended. The dev collects 0.1 ETH over 2 ETH, not 0.4 ETH.
    function test_patched_taxCutIsBasisPoints() public {
        Receiver dev = new Receiver();
        Receiver lister = new Receiver();
        NukeFund fund = new NukeFund(address(dev));
        EntityForging forging = new EntityForging(address(dev));
        fund.setTaxCut(500);
        forging.setTaxCut(500);

        (bool ok, ) = address(fund).call{value: 1 ether}("");
        assertTrue(ok, "deposit");
        assertEq(address(dev).balance, 0.05 ether, "NukeFund dev share 5%");
        assertEq(fund.getFundBalance(), 0.95 ether, "fund keeps 95%");

        forging.forgeWithListed{value: 1 ether}(address(lister));
        assertEq(address(dev).balance, 0.1 ether, "dev collects 5% of each payment");
        assertEq(address(lister).balance, 0.95 ether, "lister gets 95%");

        // 20% is 2000 bps: a larger taxCut is a larger cut, never an inverted one.
        fund.setTaxCut(2000);
        (ok, ) = address(fund).call{value: 1 ether}("");
        assertTrue(ok, "deposit");
        assertEq(address(dev).balance, 0.3 ether, "NukeFund dev share 20%");
        assertEq(fund.getFundBalance(), 1.75 ether, "fund keeps 80%");
    }

    /// The new bound: a cut above 100% is rejected on both contracts; exactly 100% is allowed.
    function test_patched_setTaxCutBounded() public {
        NukeFund fund = new NukeFund(address(new Receiver()));
        EntityForging forging = new EntityForging(address(new Receiver()));

        vm.expectRevert(bytes("Tax cut cannot exceed 100%"));
        fund.setTaxCut(10_001);
        vm.expectRevert(bytes("Tax cut cannot exceed 100%"));
        forging.setTaxCut(10_001);

        fund.setTaxCut(10_000);
        forging.setTaxCut(10_000);
        assertEq(fund.taxCut(), 10_000);
        assertEq(forging.taxCut(), 10_000);
    }

    receive() external payable {}
}
