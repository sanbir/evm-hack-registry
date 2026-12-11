// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.decreaseCollateral()
// now writes `sr.updatedAt = clock`, the line DittoETH added to
// ShortRecordFacet.decreaseCollateral() (`short.updatedAt = LibOrders.getOffsetTime()`).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/34177-h-07-valid-redemption-proposals-can-be-disputed-by-decreasin.sol";

// Patch verification for finding 34177 (DittoETH [H-07], valid redemption proposals can be
// disputed by decreasing collateral). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/34177-h-07-valid-redemption-proposals-can-be-disputed-by-decreasin_exp.sol.
//
// Run offline: forge test --offline -vv
contract DittoDecreaseCollateralPatchTest is Test {
    uint256 constant PRICE = 1 ether;

    /// Same attack, patched contract. The Exploit's run() checks that `updatedAt` stayed
    /// stale after decreaseCollateral; it no longer does, so run() reverts. The same steps
    /// replayed without that check end in a dispute that the buffer rejects.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("VULN precondition: updatedAt must stay stale after decreaseCollateral"));
        e.run();

        // Replay the attack step by step (this test contract is the attacker).
        Vulnerable v = new Vulnerable();
        Actor redeemer = new Actor();
        Actor otherShorter = new Actor();
        v.openShort(address(this), 1, 3000 ether, 1000 ether); // attacker, CR 3.0
        v.openShort(address(otherShorter), 1, 1800 ether, 1000 ether); // legit SR, CR 1.8
        v.fundEscrow(address(redeemer), 1000 ether);
        v.advanceTime(2 hours);

        redeemer.exec(address(v), abi.encodeCall(v.proposeRedemption, (address(otherShorter), 1, PRICE, 1000 ether)));
        assertEq(v.timeProposed(address(redeemer)), 2 hours, "proposal at t = 2h");

        // The decrease itself still succeeds (CR 1.75 >= 1.7), but now stamps updatedAt.
        v.decreaseCollateral(1, 1250 ether, PRICE);
        (uint88 collateral,, uint32 updatedAt) = v.shortRecords(address(this), 1);
        assertEq(collateral, 1750 ether, "collateral lowered to 1750");
        assertEq(updatedAt, 2 hours, "updatedAt refreshed to the time of the decrease");

        // updatedAt + 1h = 3h > timeProposed = 2h: the lowered SR is not valid evidence.
        vm.expectRevert(Vulnerable.InvalidRedemptionDispute.selector);
        v.disputeRedemption(address(redeemer), address(this), 1, PRICE);

        // No penalty moved: the honest redeemer keeps all 1000, the attacker gets nothing.
        assertEq(v.ethEscrowed(address(redeemer)), 1000 ether, "redeemer keeps its escrow");
        assertEq(v.ethEscrowed(address(this)), 0, "attacker extracted nothing");
    }

    /// decreaseCollateral still works for an honest shorter: collateral goes down, the
    /// initial-CR check still applies, and updatedAt records the change.
    function test_patched_decreaseCollateralStillWorks() public {
        Vulnerable v = new Vulnerable();
        v.openShort(address(this), 1, 3000 ether, 1000 ether);
        v.advanceTime(30 minutes);

        v.decreaseCollateral(1, 1000 ether, PRICE); // CR 3.0 -> 2.0
        (uint88 collateral, uint88 ercDebt, uint32 updatedAt) = v.shortRecords(address(this), 1);
        assertEq(collateral, 2000 ether, "collateral decreased");
        assertEq(ercDebt, 1000 ether, "debt unchanged");
        assertEq(updatedAt, 30 minutes, "updatedAt = time of the decrease");

        vm.expectRevert(Vulnerable.CRLowerThanMin.selector);
        v.decreaseCollateral(1, 400 ether, PRICE); // would leave CR 1.6 < 1.7

        vm.expectRevert(Vulnerable.InsufficientCollateral.selector);
        v.decreaseCollateral(1, 2001 ether, PRICE);
    }

    /// Disputes still pay when they are legitimate: a Short Record lowered more than the
    /// buffer before the proposal is valid evidence that the proposal skipped it.
    function test_patched_legitimateDisputeStillPays() public {
        Vulnerable v = new Vulnerable();
        Actor redeemer = new Actor();
        Actor otherShorter = new Actor();
        v.openShort(address(this), 1, 3000 ether, 1000 ether);
        v.openShort(address(otherShorter), 1, 1800 ether, 1000 ether);
        v.fundEscrow(address(redeemer), 1000 ether);

        v.advanceTime(1 hours);
        v.decreaseCollateral(1, 1250 ether, PRICE); // CR 1.75 at t = 1h, before any proposal
        v.advanceTime(2 hours);

        // The redeemer proposes the 1.8-CR record although a 1.75-CR record existed for 2h.
        redeemer.exec(address(v), abi.encodeCall(v.proposeRedemption, (address(otherShorter), 1, PRICE, 1000 ether)));

        v.disputeRedemption(address(redeemer), address(this), 1, PRICE);
        assertEq(v.ethEscrowed(address(redeemer)), 900 ether, "incorrect proposer pays the penalty");
        assertEq(v.ethEscrowed(address(this)), 100 ether, "disputer receives the penalty");
    }
}
