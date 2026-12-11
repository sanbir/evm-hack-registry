// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.execute() now only
// accepts an Odos payload built for the caller's own position, i.e. one whose input amount
// equals that position's amount to swap (the reduced form of binding the signed
// odosAssembledData to one borrower's index, as the Sherlock finding recommends).
// Everything else, including the Exploit and the attack it runs, is byte-for-byte the
// vulnerable file.
import "../patch/src/test/45457-autonomint-odos-data.sol";

// Patch verification for finding 45457 (Autonomint: odosAssembledData can be manipulated).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45457-autonomint-odos-data_exp.sol.
//
// Run offline: forge test --offline -vv
contract Autonomint45457PatchTest is Test {
    /// Same attack, patched code: the exploit's position has 0.05 ether of collateral to
    /// swap, but it submits a payload for 999 wei taken from elsewhere. execute() rejects it,
    /// so no partial swap is recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();
        assertEq(bug.positionAmountToSwap(address(e)), 0.05 ether, "setup: the borrower's position swaps 0.05 ether");
        assertEq(bug.output(), 0, "setup: nothing swapped yet");

        vm.expectRevert(bytes("execute: payload not built for this position"));
        e.attack();

        assertEq(bug.output(), 0, "no swap of the foreign 999-wei payload");
        assertFalse(e.success(), "attack recorded no success");
    }

    /// An honest borrower submits the payload built for its own position: the full
    /// remaining collateral is swapped.
    function test_patched_matchingPayloadStillSwaps() public {
        Vulnerable bug = new Vulnerable(); // this test contract is the borrower
        uint256 amount = bug.positionAmountToSwap(address(this));
        assertEq(amount, 0.05 ether);

        bug.execute(amount);

        assertEq(bug.output(), 0.05 ether, "the whole remaining collateral is swapped");
    }

    /// A payload built for another borrower's position is rejected too, whatever its amount.
    function test_patched_otherBorrowerCannotReusePayload() public {
        Vulnerable bug = new Vulnerable();
        address other = makeAddr("other");

        vm.prank(other);
        vm.expectRevert(bytes("execute: payload not built for this position"));
        bug.execute(0.05 ether);

        assertEq(bug.output(), 0);
    }
}
