// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: _requireValidAdjustmentInCurrentMode no longer returns when
// BorrowerOperations is off the mint list. Same checks run in both states,
// which is what Threshold shipped in commit e05abc2. The Exploit and its
// attack are otherwise unchanged.
import "../patch/src/test/54691-requirevalidadjustmentincurrentmode-bypass-when-not-in-mintl.sol";

// Patch verification for finding 54691 (mintList early-return in
// BorrowerOperations._requireValidAdjustmentInCurrentMode).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/54691-requirevalidadjustmentincurrentmode-bypass-when-not-in-mintl_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract MintListBypassPatchTest is Test {
    uint256 internal constant COLL = 300 ether;
    uint256 internal constant DEBT = 100 ether;
    // 110% — BorrowerOperations.MCR
    uint256 internal constant MCR = 11e17;

    /// Same attack, patched guard: the dust withdrawal reverts, so the run
    /// rolls back and Alice takes no collateral.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockCollateral coll = e.coll();
        THUSDToken thusd = e.thusd();
        TroveManager tm = e.tm();
        BorrowerOperations bo = e.bo();
        Alice alice = e.alice();

        assertEq(coll.balanceOf(address(bo)), COLL, "setup: collateral sits in BorrowerOperations");
        assertEq(coll.balanceOf(address(alice)), 0, "setup: alice starts at 0");
        assertEq(thusd.balanceOf(address(alice)), 0, "setup: no debt token yet");

        vm.expectRevert(bytes("ICR < MCR"));
        e.run();

        assertEq(coll.balanceOf(address(alice)), 0, "alice received nothing");
        assertEq(coll.balanceOf(address(bo)), COLL, "collateral stays in BorrowerOperations");
        assertEq(thusd.balanceOf(address(alice)), 0, "no THUSD minted");
        assertEq(tm.getTroveColl(address(alice)), 0, "no trove collateral left");
        assertEq(tm.getTroveDebt(address(alice)), 0, "no debt booked");
        console2.log("alice COLL", coll.balanceOf(address(alice)));
        console2.log("bo COLL", coll.balanceOf(address(bo)));
        console2.log("trove debt", tm.getTroveDebt(address(alice)));
    }

    /// After deprecation, a withdrawal that leaves ICR == MCR still succeeds,
    /// and one wei below MCR is rejected without moving collateral.
    function test_patched_safeWithdrawStillWorksWhenDeprecated() public {
        MockCollateral coll = new MockCollateral();
        THUSDToken thusd = new THUSDToken();
        TroveManager tm = new TroveManager();
        BorrowerOperations bo = new BorrowerOperations(thusd, tm, coll);
        Alice alice = new Alice();

        thusd.setMintList(address(bo), true);
        coll.mint(address(bo), COLL);
        alice.open(bo, COLL, DEBT);
        assertEq(tm.getTroveColl(address(alice)), COLL, "opened with full coll");
        assertEq(tm.getTroveDebt(address(alice)), DEBT, "opened with full debt");

        thusd.setMintList(address(bo), false);
        assertTrue(!thusd.mintList(address(bo)), "deprecated");

        // 300 - 190 = 110 collateral. ICR = 110e18 * 1e18 / 100e18 = 1.1e18 = MCR.
        uint256 withdrawAmt = 190 ether;
        alice.withdraw(bo, withdrawAmt);

        assertEq(tm.getTroveColl(address(alice)), 110 ether, "coll left at MCR");
        assertEq(tm.getTroveDebt(address(alice)), DEBT, "debt unchanged");
        assertEq(coll.balanceOf(address(alice)), withdrawAmt, "alice received the withdrawal");
        uint256 icr = (110 ether * 1e18) / DEBT;
        assertEq(icr, MCR, "ICR == MCR");
        console2.log("safe ICR", icr);
        console2.log("alice COLL after safe withdraw", coll.balanceOf(address(alice)));

        vm.expectRevert(bytes("ICR < MCR"));
        alice.withdraw(bo, 1);
        assertEq(tm.getTroveColl(address(alice)), 110 ether, "undersized withdraw did not move coll");
        assertEq(tm.getTroveDebt(address(alice)), DEBT, "debt still unchanged");
        assertEq(coll.balanceOf(address(alice)), withdrawAmt, "no extra collateral");
    }
}
