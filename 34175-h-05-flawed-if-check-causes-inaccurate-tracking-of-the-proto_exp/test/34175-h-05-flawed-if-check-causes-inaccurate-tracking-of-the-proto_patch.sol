// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.claimRemainingCollateral
// uses `||` instead of `&&`, the check DittoETH ships in ClaimRedemptionFacet. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto.sol";

// Patch verification for finding 34175 (DittoETH [H-05], flawed `&&` in claimRemainingCollateral).
// The control (the attack corrupts the accounting on the original code) is the PoC's own test,
// test/34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto_exp.sol.
//
// Run offline: forge test --offline -vv
contract DittoFlawedClaimCheckPatchTest is Test {
    function _ids() internal pure returns (uint8[] memory ids) {
        ids = new uint8[](3);
        ids[0] = 1;
        ids[1] = 2;
        ids[2] = 3;
    }

    function _assertInvariant(Vulnerable v, address shorter) internal view {
        (uint256 totalCol, uint256 totalDebt) = v.sumActiveShortRecords(shorter, _ids());
        assertEq(v.assetCollateral(), totalCol, "asset collateral == sum of active SRs");
        assertEq(v.assetErcDebt(), totalDebt, "asset ercDebt == sum of active SRs");
    }

    /// Same attack, patched check: the shorter's claim of SR#2 through redeemer's elapsed
    /// window reverts, the whole run is rolled back, and replaying the same sequence step by
    /// step leaves SR#2 open and the asset totals equal to the sum of active Short Records
    /// after the honest dispute.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(Vulnerable.CanOnlyClaimYourShort.selector);
        e.run();
        assertEq(address(e.v()), address(0), "run rolled back");

        // Replay the same sequence with this test contract as the shorter.
        Vulnerable v = new Vulnerable();
        Actor redeemer = new Actor();
        Actor redeemer2 = new Actor();
        Actor disputer = new Actor();
        v.openShort(address(this), 1, 10 ether, 5000 ether);
        v.openShort(address(this), 2, 10 ether, 5000 ether);
        v.openShort(address(this), 3, 50 ether, 8000 ether);

        redeemer.exec(address(v), abi.encodeCall(v.proposeRedemption, (address(this), 1, 1)));
        v.advanceTime(2);
        redeemer2.exec(address(v), abi.encodeCall(v.proposeRedemption, (address(this), 2, 1_000_000)));

        // The attack call: redeemer's window, SR#2's id.
        vm.expectRevert(Vulnerable.CanOnlyClaimYourShort.selector);
        v.claimRemainingCollateral(address(redeemer), 0, 2);

        (uint88 col2, uint88 debt2, Vulnerable.SR status2) = v.shortRecords(address(this), 2);
        assertEq(uint256(status2), uint256(Vulnerable.SR.FullyFilled), "SR#2 not closed early");
        assertEq(col2, 10 ether, "SR#2 collateral still in place");
        assertEq(debt2, 0, "SR#2 debt redeemed by redeemer2's proposal");
        assertEq(v.assetCollateral(), 70 ether, "no collateral paid out");

        // The honest dispute of redeemer2's proposal now restores an ACTIVE Short Record.
        disputer.exec(address(v), abi.encodeCall(v.disputeRedemption, (address(redeemer2), 0)));
        (col2, debt2, status2) = v.shortRecords(address(this), 2);
        assertEq(uint256(status2), uint256(Vulnerable.SR.FullyFilled), "SR#2 still active");
        assertEq(debt2, 5000 ether, "SR#2 debt restored");
        _assertInvariant(v, address(this));
        assertEq(v.assetCollateral(), 80 ether, "collateral total");
        assertEq(v.assetErcDebt(), 13000 ether, "ercDebt total");
    }

    /// The honest claim still works: once a redeemer's window has elapsed, the shorter claims
    /// the Short Record of that redeemer's proposal with its own id; a Short Record whose own
    /// redeemer's window is still open becomes claimable through that redeemer once it elapses.
    function test_patched_claimWithMatchingIdStillWorks() public {
        Vulnerable v = new Vulnerable();
        Actor redeemer = new Actor();
        Actor redeemer2 = new Actor();
        v.openShort(address(this), 1, 10 ether, 5000 ether);
        v.openShort(address(this), 2, 10 ether, 5000 ether);
        v.openShort(address(this), 3, 50 ether, 8000 ether);

        redeemer.exec(address(v), abi.encodeCall(v.proposeRedemption, (address(this), 1, 1)));
        v.advanceTime(2);
        redeemer2.exec(address(v), abi.encodeCall(v.proposeRedemption, (address(this), 2, 100)));

        // SR#1 through redeemer, matching id: allowed.
        v.claimRemainingCollateral(address(redeemer), 0, 1);
        (,, Vulnerable.SR status1) = v.shortRecords(address(this), 1);
        assertEq(uint256(status1), uint256(Vulnerable.SR.Closed), "SR#1 claimed");
        assertEq(v.assetCollateral(), 60 ether, "SR#1's 10 collateral paid out");
        _assertInvariant(v, address(this));

        // SR#2 through redeemer2 before its window: still blocked by the time check.
        vm.expectRevert(Vulnerable.TimeToDisputeHasNotElapsed.selector);
        v.claimRemainingCollateral(address(redeemer2), 0, 2);

        // A caller that is not the proposal's shorter is rejected even with the matching id.
        vm.prank(address(0xBEEF));
        vm.expectRevert(Vulnerable.CanOnlyClaimYourShort.selector);
        v.claimRemainingCollateral(address(redeemer), 0, 1);

        // After redeemer2's window, SR#2 is claimable through redeemer2 with its own id.
        v.advanceTime(100);
        v.claimRemainingCollateral(address(redeemer2), 0, 2);
        (,, Vulnerable.SR status2) = v.shortRecords(address(this), 2);
        assertEq(uint256(status2), uint256(Vulnerable.SR.Closed), "SR#2 claimed");
        assertEq(v.assetCollateral(), 50 ether, "only SR#3 collateral left");
        assertEq(v.assetErcDebt(), 8000 ether, "only SR#3 debt left");
        _assertInvariant(v, address(this));
    }
}
