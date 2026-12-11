// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): disputeRedemption() no longer
// credits a Short Record that was closed before the dispute; the proposed collateral and
// debt go to the protocol's always-open TAPP Short Record instead, the fix DittoETH shipped
// (DisputeRedemptionFacet, code-423n4/2024-07-dittoeth). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t.sol";

// Patch verification for finding 34176 (DittoETH [H-06]).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract DittoDisputeClosedSRPatchTest is Test {
    uint8 constant TAPP_ID = 2;

    /// Same attack, patched contract. Part 1: the Exploit's own run() now reverts on its
    /// "harm" check, because the closed Short Record is no longer re-credited.
    /// Part 2: the same propose -> exit -> dispute sequence, step by step, to assert where
    /// the 5 ether went: the TAPP's live Short Record, not the dead one.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("SR#3's stale collateral field should be re-credited with 5 more ether"));
        e.run();

        Vulnerable v = new Vulnerable();
        address redeemer = makeAddr("redeemer");
        v.openShort(address(this), 3, 20 ether, 8000 ether);
        v.proposeRedemption(redeemer, address(this), 3, 5 ether, 2000 ether);
        v.exitShort(3); // ordinary exit, SR#3 is Closed with its stale 15 ether field
        uint256 dethAfterExit = v.dethCollateral();

        vm.prank(makeAddr("disputer"));
        v.disputeRedemption(redeemer, 0);

        // The closed Short Record is untouched: no collateral lands on a dead struct.
        (uint88 col, uint88 debt, Vulnerable.SR status) = v.shortRecords(address(this), 3);
        assertEq(uint256(status), uint256(Vulnerable.SR.Closed), "SR#3 stays Closed");
        assertEq(col, 15 ether, "SR#3 not re-credited (stale field unchanged)");
        assertEq(debt, 6000 ether, "SR#3 debt not re-credited");

        // The disputed 5 ether / 2000 debt sit on the TAPP's Short Record, which is open.
        (uint88 tCol, uint88 tDebt, Vulnerable.SR tStatus) = v.shortRecords(address(v), TAPP_ID);
        assertEq(uint256(tStatus), uint256(Vulnerable.SR.FullyFilled), "TAPP SR is live");
        assertEq(tCol, 5 ether, "TAPP SR holds the disputed collateral");
        assertEq(tDebt, 2000 ether, "TAPP SR holds the disputed debt");

        // The global total grows by exactly the amount now held by a live Short Record.
        assertEq(v.dethCollateral(), dethAfterExit + tCol, "global total matches the live credit");
    }

    /// The dispute still works for open Short Records: in a slate with one closed and one
    /// open SR, the open one gets its collateral and debt back (and can still exit), the
    /// closed one's share goes to the TAPP.
    function test_patched_disputeRestoresOpenShortRecords() public {
        Vulnerable v = new Vulnerable();
        address redeemer = makeAddr("redeemer");
        address alice = makeAddr("alice");
        v.openShort(address(this), 3, 20 ether, 8000 ether);
        v.openShort(alice, 4, 30 ether, 9000 ether);
        v.proposeRedemption(redeemer, address(this), 3, 5 ether, 2000 ether);
        v.proposeRedemption(redeemer, alice, 4, 6 ether, 1500 ether);

        v.exitShort(3); // only SR#3 is closed before the dispute

        vm.prank(makeAddr("disputer"));
        v.disputeRedemption(redeemer, 0);

        (uint88 aCol, uint88 aDebt, Vulnerable.SR aStatus) = v.shortRecords(alice, 4);
        assertEq(uint256(aStatus), uint256(Vulnerable.SR.PartialFill), "open SR stays open");
        assertEq(aCol, 30 ether, "open SR gets its full collateral back");
        assertEq(aDebt, 9000 ether, "open SR gets its full debt back");

        (uint88 tCol, uint88 tDebt,) = v.shortRecords(address(v), TAPP_ID);
        assertEq(tCol, 5 ether, "only the closed SR's share goes to the TAPP");
        assertEq(tDebt, 2000 ether, "only the closed SR's debt goes to the TAPP");

        // The restored credit stays claimable: alice can exit normally.
        vm.prank(alice);
        v.exitShort(4);
        (,, Vulnerable.SR aAfter) = v.shortRecords(alice, 4);
        assertEq(uint256(aAfter), uint256(Vulnerable.SR.Closed), "alice exited");
    }
}
