// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SettlementBranch.fillOrder's
// margin check requires the balance to cover the opening fees PLUS the fixed
// LIQUIDATION_FEE_USD, as Zaros's fixed _fillOrder does (validateMarginRequirement with
// orderFee + settlementFee + liquidationFee). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/37983-settlementbranch-fillorder-does-not-guarantee-the-collateral.sol";

// Patch verification for finding 37983 (fillOrder does not reserve the future liquidation fee).
// The control (the under-collateralised position opens and its liquidation shorts both the
// fee recipient and the market-making engine) is the PoC's own test,
// test/37983-settlementbranch-fillorder-does-not-guarantee-the-collateral_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37983PatchTest is Test {
    /// Same attack, patched SettlementBranch: depositing 4 and paying 3 in opening fees
    /// would leave 1 < 5 for the liquidation fee, so fillOrder reverts and no position opens.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        SettlementBranch settlement = exploit.settlement();
        uint256 accountId = exploit.ACCOUNT_ID();

        vm.expectRevert(bytes("insufficient margin for opening and liquidation fees"));
        exploit.run();

        // The whole run rolled back: no margin booked, no fees taken, nothing liquidated.
        assertEq(settlement.marginBalance(accountId), 0, "no position, no margin left behind");

        // The same trade on its own is refused at fill time, before any fee is charged.
        settlement.deposit(accountId, 4e18);
        vm.expectRevert(bytes("insufficient margin for opening and liquidation fees"));
        settlement.fillOrder(accountId, 2e18, 1e18);
        assertEq(settlement.marginBalance(accountId), 4e18, "trader keeps the 4 deposited");
        console2.log("patched: 4 deposited, fillOrder(2,1) refused, margin kept", settlement.marginBalance(accountId));
    }

    /// A position that leaves exactly the liquidation fee behind still opens, and its
    /// liquidation pays the full fixed fee: the patched check is >=, not >.
    function test_patched_fillOrderAtLiquidationFeeBoundary() public {
        SettlementBranch settlement = new SettlementBranch();
        LiquidationBranch liquidation = new LiquidationBranch(settlement, address(0xFEE), address(0x1234));

        settlement.deposit(1, 8e18); // opening fees 3 + liquidation fee 5
        settlement.fillOrder(1, 2e18, 1e18);
        assertEq(settlement.marginBalance(1), 5e18, "exactly the liquidation fee left");

        (uint256 feePaid, uint256 marketMakingPaid) = liquidation.liquidate(1, 0);
        assertEq(feePaid, 5e18, "full fixed fee paid");
        assertEq(marketMakingPaid, 0, "no pnl owed");

        // One wei less is refused.
        settlement.deposit(2, 8e18 - 1);
        vm.expectRevert(bytes("insufficient margin for opening and liquidation fees"));
        settlement.fillOrder(2, 2e18, 1e18);
    }

    /// The PoC's honest control flow on the patched code: 12 deposited, 3 in fees, 9 left;
    /// liquidation pays the full fee (5) and the full pnl (3).
    function test_patched_sufficientMarginLiquidatesCleanly() public {
        SettlementBranch settlement = new SettlementBranch();
        LiquidationBranch liquidation = new LiquidationBranch(settlement, address(0xFEE), address(0x1234));

        settlement.deposit(1, 12e18);
        settlement.fillOrder(1, 2e18, 1e18);
        assertEq(settlement.marginBalance(1), 9e18, "opening fees deducted");

        (uint256 feePaid, uint256 marketMakingPaid) = liquidation.liquidate(1, 3e18);
        assertEq(feePaid, 5e18, "full fixed fee paid");
        assertEq(marketMakingPaid, 3e18, "full pnl paid");
        assertEq(settlement.marginBalance(1), 1e18, "remainder stays with the trader");
    }
}
