// SPDX-License-Identifier: MIT
pragma solidity ^0.8.25;

import {Test} from "forge-std/Test.sol";
import {console2} from "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidationBranch.liquidateAccount
// passes the account's real unrealized loss plus its required maintenance margin as the pnl
// deduction, the form Zaros shipped (|unrealized PnL| + required maintenance margin). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import {MockToken, TradingAccount, LiquidationBranch, Exploit} from
    "../patch/src/test/37995-wrong-parameter-passed-in-tradingaccountdeductaccountmargin.sol";

// Patch verification for finding 37995 (wrong pnl argument to deductAccountMargin on liquidation).
// The control (the liquidated trader withdraws the 30,000 excess on the original code) is the PoC's
// own test, test/37995-wrong-parameter-passed-in-tradingaccountdeductaccountmargin_exp.sol.
//
// Run offline: forge test --offline -vv
contract WrongDeductAccountMarginParamPatchTest is Test {
    uint256 internal constant ACCOUNT_ID = 1;
    uint256 internal constant DEPOSIT = 100_000e18;
    uint256 internal constant REAL_LOSS = 60_000e18;
    uint256 internal constant MAINTENANCE_MARGIN = 30_000e18;
    uint256 internal constant LIQUIDATION_FEE = 1_000e18;

    /// Same run, patched LiquidationBranch: the real 60,000 loss is deducted, so the exploit's check
    /// that only the buggy 31,000 was liquidated fails and the run is rolled back. Replaying the same
    /// liquidation on the same contracts, the trader can no longer withdraw the inflated 69,000.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockToken token = exploit.token();
        TradingAccount ta = exploit.tradingAccount();
        LiquidationBranch lb = exploit.liquidationBranch();
        address feeRecipient = exploit.feeRecipient();

        vm.expectRevert(bytes("unexpected liquidated collateral (bug)"));
        exploit.run();

        // The run was rolled back: the trader got nothing, nothing was left in the account.
        assertEq(token.balanceOf(address(exploit)), 0, "trader got nothing");
        assertEq(token.balanceOf(feeRecipient), 0, "nothing moved");
        assertEq(ta.marginCollateralBalance(ACCOUNT_ID), 0, "no inflated balance");

        // The same deposit and liquidation, step by step, against the patched contracts.
        token.mint(address(ta), DEPOSIT);
        ta.credit(ACCOUNT_ID, DEPOSIT);
        uint256 liquidated = lb.liquidateAccount(ACCOUNT_ID, REAL_LOSS, MAINTENANCE_MARGIN, LIQUIDATION_FEE);
        assertEq(liquidated, 91_000e18, "60,000 loss + 30,000 maintenance margin + 1,000 fee");
        assertEq(token.balanceOf(feeRecipient), 91_000e18, "protocol receives the real loss");

        uint256 withdrawn = ta.withdrawMarginUsd(ACCOUNT_ID, address(this));
        assertEq(withdrawn, 9_000e18, "trader withdraws only what is left after the real loss");
        assertLt(withdrawn, 39_000e18, "never more than deposit - loss - fee");
        assertEq(token.balanceOf(address(ta)), 0, "account fully settled");
        console2.log("patched liquidated collateral", liquidated / 1e18);
        console2.log("patched trader withdrawal", withdrawn / 1e18);
    }

    /// Honest flows on the patched contracts: a liquidation deducts loss + maintenance margin + fee
    /// and leaves the rest withdrawable; a deduction larger than the balance is capped at the
    /// balance; an account that is never liquidated withdraws its whole deposit.
    function test_patched_liquidationDeductsLossAndMarginAndKeepsRemainder() public {
        MockToken token = new MockToken();
        TradingAccount ta = new TradingAccount(token);
        address feeRecipient = address(0xFEE);
        LiquidationBranch lb = new LiquidationBranch(ta, feeRecipient);

        // Loss smaller than the maintenance margin: 20,000 + 30,000 + 1,000 = 51,000 deducted.
        token.mint(address(ta), DEPOSIT);
        ta.credit(1, DEPOSIT);
        assertEq(lb.liquidateAccount(1, 20_000e18, MAINTENANCE_MARGIN, LIQUIDATION_FEE), 51_000e18, "deducted");
        assertEq(ta.marginCollateralBalance(1), 49_000e18, "remainder");
        assertEq(ta.withdrawMarginUsd(1, address(this)), 49_000e18, "remainder withdrawn");
        assertEq(token.balanceOf(address(this)), 49_000e18, "trader paid out");

        // Deduction above the balance: capped at the 100,000 balance, nothing left to withdraw.
        token.mint(address(ta), DEPOSIT);
        ta.credit(2, DEPOSIT);
        assertEq(lb.liquidateAccount(2, 95_000e18, MAINTENANCE_MARGIN, LIQUIDATION_FEE), DEPOSIT, "capped");
        assertEq(ta.marginCollateralBalance(2), 0, "account emptied");
        assertEq(token.balanceOf(feeRecipient), 51_000e18 + DEPOSIT, "fee recipient total");

        // No liquidation: the full deposit is withdrawable.
        token.mint(address(ta), DEPOSIT);
        ta.credit(3, DEPOSIT);
        assertEq(ta.withdrawMarginUsd(3, address(0xBEEF)), DEPOSIT, "untouched account");
        assertEq(token.balanceOf(address(0xBEEF)), DEPOSIT, "paid");
    }
}
