// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidationLogic.burnDebtTokens
// computes the interest rates first and transfers the repayment into the xToken last, the
// reorder ParaSpace shipped in paraspace-core commit fe9f940 (PR #266). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/15976-h-03-interest-rates-are-incorrect-on-liquidation-code4rena-p.sol";

// Patch verification for finding 15976 (ParaSpace H-03, interest rates are incorrect on
// liquidation). The control (the double count happens on the original code) is the PoC's own
// test, test/15976-h-03-interest-rates-are-incorrect-on-liquidation-code4rena-p_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding15976PatchTest is Test {
    // xToken 100, debt 100, repay 50 -> debt 50, liquidity 150:
    // usage = 50 / (150 + 50) = 0.25 ray; rate = 0.1 ray * 0.25 * (1 - 10%) = 0.0225 ray.
    uint256 internal constant CORRECT_RATE = 2.25e25;
    // What the vulnerable order produced: liquidity counted as 200 -> usage 50 / 250 = 0.2 ray.
    uint256 internal constant BUGGY_RATE = 1.8e25;

    /// Same run, patched LiquidationLogic: the liquidation path now yields the same rate as the
    /// control path, so the exploit's check that the buggy rate is lower fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LiquidationLogic buggy = e.buggy();
        MockERC20 debt = e.debt();
        address vault = address(e.vault());

        vm.expectRevert(bytes("buggy understates liquidity rate"));
        e.run();

        // The run was rolled back.
        assertEq(e.buggyLiquidityRate(), 0, "no rate recorded by the exploit");
        assertEq(buggy.totalVariableDebt(), 100 ether, "debt untouched");
        assertEq(debt.balanceOf(vault), 100 ether, "xToken untouched");

        // The same liquidation (repay 50 against liquidity 100 and debt 100) on the patched
        // logic gives the correct rate, not the understated one.
        buggy.burnDebtTokens(address(e), 50 ether);
        uint256 rate = buggy.lastLiquidityRate();
        assertEq(rate, CORRECT_RATE, "liquidity rate is the true 0.0225 ray");
        assertGt(rate, BUGGY_RATE, "not the understated 0.018 ray");
        assertEq(debt.balanceOf(vault), 150 ether, "repayment reached the xToken");
        assertEq(buggy.totalVariableDebt(), 50 ether, "debt reduced");
        console2.log("patched liquidity rate (ray)");
        console2.log(rate);
    }

    /// The patched liquidation still moves the funds and burns the debt, and the rate it
    /// stores is the rate the strategy reports for the reserve once the repayment has landed
    /// (liquidityAdded = 0 afterwards). A second liquidation that clears the debt gives 0.
    function test_patched_liquidationRepaysAndRatesMatchReserve() public {
        MockERC20 debt = new MockERC20();
        XTokenVault vault = new XTokenVault();
        InterestRateStrategy strategy = new InterestRateStrategy();
        LiquidationLogic logic = new LiquidationLogic(debt, address(vault), strategy);

        debt.mint(address(vault), 100 ether);
        debt.mint(address(this), 100 ether);
        debt.approve(address(logic), type(uint256).max);
        logic.setDebt(100 ether);

        logic.burnDebtTokens(address(this), 50 ether);
        assertEq(debt.balanceOf(address(vault)), 150 ether, "xToken received the repayment");
        assertEq(debt.balanceOf(address(this)), 50 ether, "payer debited once");
        assertEq(logic.totalVariableDebt(), 50 ether, "debt burned");
        assertEq(logic.lastLiquidityRate(), CORRECT_RATE, "rate");

        (uint256 reserveRate,) = strategy.calculateInterestRates(
            InterestRateStrategy.CalcParams({
                liquidityAdded: 0,
                liquidityTaken: 0,
                totalVariableDebt: logic.totalVariableDebt(),
                reserveFactor: logic.RESERVE_FACTOR(),
                reserve: address(debt),
                xToken: address(vault)
            })
        );
        assertEq(logic.lastLiquidityRate(), reserveRate, "stored rate = rate of the post-liquidation reserve");

        logic.burnDebtTokens(address(this), 50 ether);
        assertEq(debt.balanceOf(address(vault)), 200 ether, "second repayment received");
        assertEq(logic.totalVariableDebt(), 0, "debt cleared");
        assertEq(logic.lastLiquidityRate(), 0, "no debt, no liquidity rate");
    }
}
