// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossChainRouter._handleLiquidationExecute
// sends repayAmount, not the seize amount, in the LIQUIDATION_SUCCESS message, as the Sherlock
// finding recommends. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/58388-h-19-cross-chain-liquidation-uses-collateral-seize-amount-in.sol";

// Patch verification for finding 58388 (LEND H-19: cross-chain liquidation reduces debt by the seize).
// The control (debt falls by the seize on the original code) is the PoC's own test,
// test/58388-h-19-cross-chain-liquidation-uses-collateral-seize-amount-in_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58388PatchTest is Test {
    address internal constant BORROWER = address(0xB0B);

    /// Same run, patched router: the success message books the 100 repay, so the exploit's
    /// check that debt fell by the 150 seize fails and the whole liquidation is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CrossChainRouter router = e.router();
        MockERC20 debt = e.debt();
        MockERC20 collateral = e.collateral();

        vm.expectRevert(bytes("reduced by seize"));
        e.run();

        // Rolled back: the borrower still owes 200, no debt was erased.
        assertEq(router.borrowerDebt(), 200 ether, "debt untouched");
        assertEq(router.debtReducedBy(), 0, "nothing booked");
        assertEq(router.cashIn(), 0, "no cash in");
        assertEq(debt.balanceOf(address(router)), 0, "no repay escrowed");
        assertEq(collateral.balanceOf(address(e)), 0, "no collateral paid out");

        // The same liquidation, outside the exploit's assertions: debt falls by the 100 repaid.
        debt.mint(address(this), 100 ether);
        collateral.mint(address(router), 150 ether);
        debt.approve(address(router), 100 ether);
        router.liquidate(100 ether);
        assertEq(router.cashIn(), 100 ether, "cash in");
        assertEq(router.debtReducedBy(), 100 ether, "debt reduced by the repay");
        assertEq(router.borrowerDebt(), 100 ether, "debt left 100, not 50");
        assertEq(router.debtReducedBy() - router.cashIn(), 0, "no gap");
        console2.log("patched debt left", router.borrowerDebt());
    }

    /// The patched router still liquidates correctly: the liquidator gets the 150 seize less
    /// the 10 percent protocol share, and each liquidation reduces debt by exactly its repay.
    function test_patched_liquidationRepaysExactlyTheRepay() public {
        MockERC20 debt = new MockERC20("DEBT");
        MockERC20 collateral = new MockERC20("COL");
        CrossChainRouter router = new CrossChainRouter(debt, collateral, BORROWER);
        collateral.mint(address(router), 300 ether);
        debt.mint(address(this), 200 ether);
        debt.approve(address(router), type(uint256).max);

        router.liquidate(100 ether);
        assertEq(router.borrowerDebt(), 100 ether, "first: 200 - 100");
        assertEq(router.debtReducedBy(), 100 ether, "first: reduced by repay");
        assertEq(router.seizedForLiquidator(), 135 ether, "first: 150 seize - 15 protocol share");
        assertEq(collateral.balanceOf(address(this)), 135 ether, "first: liquidator collateral");
        assertEq(collateral.balanceOf(address(router)), 165 ether, "first: router keeps 15 share");

        router.liquidate(100 ether);
        assertEq(router.borrowerDebt(), 0, "second: fully repaid");
        assertEq(router.debtReducedBy(), 100 ether, "second: reduced by repay");
        assertEq(collateral.balanceOf(address(this)), 270 ether, "second: liquidator collateral");
        assertEq(debt.balanceOf(address(router)), 200 ether, "both repays escrowed");

        // A third liquidation would repay debt that no longer exists: it underflows and reverts.
        debt.mint(address(this), 100 ether);
        collateral.mint(address(router), 150 ether);
        vm.expectRevert();
        router.liquidate(100 ether);
    }
}
