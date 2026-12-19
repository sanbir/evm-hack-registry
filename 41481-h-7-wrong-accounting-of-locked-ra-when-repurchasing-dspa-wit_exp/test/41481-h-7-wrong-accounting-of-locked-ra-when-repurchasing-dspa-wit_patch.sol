// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Psm.unsafeIssueToLv no
// longer adds the CT-mint slice to locked and to the buyer's credit. That RA was
// already counted by lockUnchecked. Everything else is the vulnerable file,
// including PsmFixed and the Exploit run.
import "../patch/src/test/41481-h-7-wrong-accounting-of-locked-ra-when-repurchasing-dspa-wit.sol";

// Patch verification for finding 41481 (repurchase counts the CT-mint fee twice).
// The control (the double count happens on the original code) is the PoC's own test,
// test/41481-h-7-wrong-accounting-of-locked-ra-when-repurchasing-dspa-wit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41481PatchTest is Test {
    /// Same run, patched PSM: locked stays 1100, so the exploit's check that it
    /// reached 1103 reverts and the 1000 RA backing the victim never moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RaToken ra = e.ra();
        Psm psm = e.psm();
        address victim = e.victim();

        assertEq(ra.balanceOf(address(e)), 100 ether, "setup: buyer holds 100");
        assertEq(ra.balanceOf(address(psm)), 1000 ether, "setup: PSM holds 1000");
        assertEq(psm.credit(victim), 1000 ether, "setup: victim credited 1000");
        assertEq(psm.locked(), 1000 ether, "setup: locked 1000");

        vm.expectRevert(bytes("locked"));
        e.run();

        assertEq(ra.balanceOf(address(e)), 100 ether, "buyer still holds the 100");
        assertEq(ra.balanceOf(address(psm)), 1000 ether, "PSM still holds the victim's 1000");
        assertEq(psm.credit(victim), 1000 ether, "victim still credited 1000");
        assertEq(psm.credit(address(e)), 0, "buyer credited nothing");
        assertEq(psm.locked(), 1000 ether, "locked unchanged");
        assertEq(e.withdrawn(), 0, "nothing withdrawn");
        assertEq(e.shortfall(), 0, "no shortfall");
        console2.log("patched run reverted; PSM RA");
        console2.log(ra.balanceOf(address(psm)));
    }

    /// An honest repurchase credits the deposited RA once. The buyer redeems 100
    /// and the victim redeems 1000, in either order, and the PSM is left empty.
    function test_patched_repurchasePaysBuyerAndVictim() public {
        (uint256 buyerFirst, uint256 victimFirst) = _repurchaseAndExit(true);
        (uint256 buyerSecond, uint256 victimSecond) = _repurchaseAndExit(false);

        assertEq(buyerFirst, 100 ether, "buyer first: buyer gets 100");
        assertEq(victimFirst, 1000 ether, "buyer first: victim gets 1000");
        assertEq(buyerSecond, 100 ether, "victim first: buyer gets 100");
        assertEq(victimSecond, 1000 ether, "victim first: victim gets 1000");
        console2.log("honest buyer redemption");
        console2.log(buyerFirst);
        console2.log("honest victim redemption");
        console2.log(victimFirst);
    }

    function _repurchaseAndExit(bool buyerFirst) internal returns (uint256 buyerGot, uint256 victimGot) {
        RaToken ra = new RaToken();
        address victim = address(0xBEEF);
        Psm psm = new Psm(ra, victim);
        ra.mint(address(psm), 1000 ether);
        ra.mint(address(this), 100 ether);
        psm.seed(victim, 1000 ether);
        ra.approve(address(psm), type(uint256).max);

        psm.repurchase(100 ether);
        assertEq(psm.locked(), 1100 ether, "locked once");
        assertEq(psm.credit(address(this)), 100 ether, "buyer credited the deposit");
        assertEq(psm.credit(victim), 1000 ether, "victim credit unchanged");
        assertEq(ra.balanceOf(address(psm)), 1100 ether, "cash matches locked");

        if (buyerFirst) {
            buyerGot = psm.redeem(address(this));
            victimGot = psm.redeem(victim);
        } else {
            victimGot = psm.redeem(victim);
            buyerGot = psm.redeem(address(this));
        }
        assertEq(ra.balanceOf(address(psm)), 0, "empty");
        assertEq(psm.credit(address(this)), 0, "buyer credit cleared");
        assertEq(psm.credit(victim), 0, "victim credit cleared");
    }
}
