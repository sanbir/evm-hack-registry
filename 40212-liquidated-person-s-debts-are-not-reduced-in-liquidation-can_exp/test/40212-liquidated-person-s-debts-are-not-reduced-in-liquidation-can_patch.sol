// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.liquidate() subtracts
// burnAmount from debtOf[user] before paying the collateral out, the modifyPosition(-burnAmount)
// call Cryptex added in tcapv2.0 commit 50c7925a. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/40212-liquidated-person-s-debts-are-not-reduced-in-liquidation-can.sol";

// Patch verification for finding 40212 (liquidation never reduces the borrower's debt).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/40212-liquidated-person-s-debts-are-not-reduced-in-liquidation-can_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40212PatchTest is Test {
    uint256 constant AMOUNT = 1000 ether;

    /// Same attack, patched Vault: the first liquidation clears the 1000 debt, so the second
    /// liquidation hits the "healthy" guard and the whole run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token collateral = e.collateral();
        Vault vault = e.vault();
        address borrower = address(e.borrower());

        vm.expectRevert(bytes("healthy"));
        e.run();

        // Nothing was seized and no position is left behind.
        assertEq(e.seized(), 0, "seized");
        assertEq(collateral.balanceOf(address(e)), 0, "liquidator holds no collateral");
        assertEq(vault.debtOf(borrower), 0, "no debt");
        assertEq(vault.collateralOf(borrower), 0, "no collateral booked");
    }

    /// The attack's steps one by one on the patched Vault: the first liquidation still pays
    /// the liquidator 1000 and repays the 1000 debt; the second deposit stays with the borrower.
    function test_patched_secondDepositIsKept() public {
        Token collateral = new Token("COLL");
        Token tcap = new Token("TCAP");
        Pocket pocket = new Pocket(collateral);
        Vault vault = new Vault(collateral, tcap, pocket);
        Borrower borrower = new Borrower();
        collateral.mint(address(borrower), 2 * AMOUNT);
        tcap.mint(address(this), 2 * AMOUNT);

        borrower.open(vault, collateral, AMOUNT);
        vault.liquidate(address(borrower), 1, AMOUNT);
        assertEq(collateral.balanceOf(address(this)), AMOUNT, "first liquidation pays 1000");
        assertEq(tcap.balanceOf(address(this)), AMOUNT, "1000 TCAP burned");
        assertEq(vault.debtOf(address(borrower)), 0, "debt repaid by the burn");

        borrower.depositMore(vault, collateral, AMOUNT);
        vm.expectRevert(bytes("healthy"));
        vault.liquidate(address(borrower), 1, AMOUNT);

        assertEq(collateral.balanceOf(address(this)), AMOUNT, "only the first seizure");
        assertEq(vault.collateralOf(address(borrower)), AMOUNT, "second deposit kept");
        assertEq(collateral.balanceOf(address(pocket)), AMOUNT, "pocket still holds it");
    }

    /// A partial liquidation reduces the debt by exactly the burned TCAP, and a burn larger
    /// than the outstanding debt is rejected instead of being accepted for free.
    function test_patched_liquidationReducesDebtByBurn() public {
        Token collateral = new Token("COLL");
        Token tcap = new Token("TCAP");
        Pocket pocket = new Pocket(collateral);
        Vault vault = new Vault(collateral, tcap, pocket);
        Borrower borrower = new Borrower();
        collateral.mint(address(borrower), AMOUNT);
        tcap.mint(address(this), 2 * AMOUNT);

        borrower.open(vault, collateral, AMOUNT);
        assertEq(vault.debtOf(address(borrower)), AMOUNT, "debt opened");

        vm.expectRevert(stdError.arithmeticError);
        vault.liquidate(address(borrower), 1, AMOUNT + 1);

        vault.liquidate(address(borrower), 1, 400 ether);
        assertEq(vault.debtOf(address(borrower)), 600 ether, "debt reduced by the 400 burned");
        assertEq(tcap.balanceOf(address(this)), 2 * AMOUNT - 400 ether, "400 TCAP burned");
        assertEq(collateral.balanceOf(address(this)), AMOUNT, "collateral paid out");
    }
}
