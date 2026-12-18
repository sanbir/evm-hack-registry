// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

// Patch verification for the Zentra Finance (Sep 2026) silent-cap aToken burn.
//
// The fix (patch/fix.diff): ScaledBalanceTokenBase._burnScaled still caps a scaled burn
// that overshoots the user's scaled balance, but only after requiring the requested
// `amount` to be covered by that balance as the Pool sizes it
// (`scaledBalance.rayMul(index)`), i.e. only the 1-wei ceil-rounding overshoot of
// withdraw(max) / full liquidation. Anything larger reverts with Errors '32'
// (NOT_ENOUGH_AVAILABLE_USER_BALANCE).
//
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain AToken implementation's exact compiler settings (0.8.19, viaIR,
// 1 run), immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// The zctUSD / zUSDC proxies DELEGATECALL into this implementation, so etching it patches both.
//
// Run offline: _shared/run_poc.sh 2026-09-ZentraFinance_exp -vv

import "./ZentraFinance_exp.sol";

interface IZentraPoolExt {
    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external;
    function borrow(address asset, uint256 amount, uint256 interestRateMode, uint16 referralCode, address onBehalfOf)
        external;
    function repayWithATokens(address asset, uint256 amount, uint256 interestRateMode) external returns (uint256);
    function withdraw(address asset, uint256 amount, address to) external returns (uint256);
}

contract ZentraFinancePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x62ff719abcaedead9055ba980fce3821ebdda694.hex";
    IZentraPoolExt constant ZPOOL = IZentraPoolExt(POOL);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8563", FORK_BLOCK);
        vm.label(POOL, "Zentra Pool");
        vm.label(ZCTUSD, "zctUSD");
        vm.label(ZUSDC, "zUSDC");
        vm.label(ATOKEN_IMPL, "Zentra AToken impl");
    }

    function _applyPatch() internal {
        vm.etch(ATOKEN_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployExploit() internal returns (ZentraFinanceExploit) {
        return new ZentraFinanceExploit(ATTACKER);
    }

    /// Control: on the original AToken the same exploit drains ~140k ctUSD from the vault
    /// while zctUSD's scaled supply (the depositors' claims) is unchanged.
    function test_vulnerable_exploitDrainsVault() public {
        ZentraFinanceExploit exploit = _deployExploit();
        uint256 attackerBefore = IERC20(CTUSD).balanceOf(ATTACKER);
        uint256 vaultBefore = IERC20(CTUSD).balanceOf(ZCTUSD);
        uint256 scaledBefore = IScaledAToken(ZCTUSD).scaledTotalSupply();

        vm.prank(ATTACKER);
        exploit.attack();

        uint256 profit = IERC20(CTUSD).balanceOf(ATTACKER) - attackerBefore;
        uint256 vaultAfter = IERC20(CTUSD).balanceOf(ZCTUSD);
        emit log_named_decimal_uint("vulnerable: attacker ctUSD profit", profit, 6);
        emit log_named_decimal_uint("vulnerable: vault ctUSD before", vaultBefore, 6);
        emit log_named_decimal_uint("vulnerable: vault ctUSD after", vaultAfter, 6);
        assertGt(profit, 139_000e6, "vulnerable AToken should be drained");
        assertEq(IScaledAToken(ZCTUSD).scaledTotalSupply(), scaledBefore, "claims unchanged");
    }

    /// Same exploit contract, same calls, same fork block, patched AToken: the zero-aToken
    /// repayWithATokens reverts with '32' and the whole attack unwinds.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        ZentraFinanceExploit exploit = _deployExploit();
        uint256 attackerBefore = IERC20(CTUSD).balanceOf(ATTACKER);
        uint256 vaultBefore = IERC20(CTUSD).balanceOf(ZCTUSD);
        uint256 scaledBefore = IScaledAToken(ZCTUSD).scaledTotalSupply();
        uint256 usdcVaultBefore = IERC20(USDC_E).balanceOf(ZUSDC);

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("32")); // Errors.NOT_ENOUGH_AVAILABLE_USER_BALANCE
        exploit.attack();

        emit log_named_decimal_uint("patched: attacker ctUSD", IERC20(CTUSD).balanceOf(ATTACKER), 6);
        emit log_named_decimal_uint("patched: vault ctUSD after", IERC20(CTUSD).balanceOf(ZCTUSD), 6);
        assertEq(IERC20(CTUSD).balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(IERC20(CTUSD).balanceOf(ZCTUSD), vaultBefore, "zctUSD vault keeps its ctUSD");
        assertEq(IERC20(USDC_E).balanceOf(ZUSDC), usdcVaultBefore, "zUSDC vault keeps its USDC.e");
        assertEq(IScaledAToken(ZCTUSD).scaledTotalSupply(), scaledBefore, "claims unchanged");
    }

    /// An honest borrower who DOES hold aTokens can still repay with them, including the
    /// `type(uint256).max` form, and the burn destroys real claims.
    function test_patched_repayWithATokensStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(USDC_E, alice, 10_000e6);
        deal(CTUSD, alice, 2_000e6);

        vm.startPrank(alice);
        IERC20(USDC_E).approve(POOL, type(uint256).max);
        IERC20(CTUSD).approve(POOL, type(uint256).max);
        ZPOOL.supply(USDC_E, 10_000e6, alice, 0); // collateral
        ZPOOL.borrow(CTUSD, 1_000e6, VARIABLE, 0, alice);
        ZPOOL.supply(CTUSD, 2_000e6, alice, 0); // alice now holds ~2,000 zctUSD

        uint256 debtBefore = IERC20(VAR_DEBT_CTUSD).balanceOf(alice);
        uint256 zBefore = IERC20(ZCTUSD).balanceOf(alice);
        uint256 scaledSupplyBefore = IScaledAToken(ZCTUSD).scaledTotalSupply();
        uint256 repaid = ZPOOL.repayWithATokens(CTUSD, debtBefore, VARIABLE);
        vm.stopPrank();

        uint256 zAfter = IERC20(ZCTUSD).balanceOf(alice);
        emit log_named_decimal_uint("patched: debt repaid with zctUSD", repaid, 6);
        emit log_named_decimal_uint("patched: alice zctUSD before", zBefore, 6);
        emit log_named_decimal_uint("patched: alice zctUSD after", zAfter, 6);
        assertEq(repaid, debtBefore, "full debt repaid");
        assertEq(IERC20(VAR_DEBT_CTUSD).balanceOf(alice), 0, "no debt left");
        assertApproxEqAbs(zBefore - zAfter, debtBefore, 1, "zctUSD burned for the repaid debt");
        assertLt(IScaledAToken(ZCTUSD).scaledTotalSupply(), scaledSupplyBefore, "claims destroyed");

        // A second, oversize aToken repay from a user who no longer has enough aTokens reverts.
        vm.prank(alice);
        ZPOOL.borrow(CTUSD, 3_000e6, VARIABLE, 0, alice);
        vm.prank(alice);
        vm.expectRevert(bytes("32"));
        ZPOOL.repayWithATokens(CTUSD, 3_000e6, VARIABLE);
    }

    /// withdraw(max), the path the original cap was written for, still returns the full
    /// balance after interest has accrued (the 1-wei ceil-rounding overshoot is still absorbed).
    function test_patched_withdrawMaxStillWorks() public {
        _applyPatch();
        address bob = makeAddr("bob");
        deal(CTUSD, bob, 12_345_678_901);

        vm.startPrank(bob);
        IERC20(CTUSD).approve(POOL, type(uint256).max);
        ZPOOL.supply(CTUSD, 12_345_678_901, bob, 0);
        vm.stopPrank();

        vm.warp(block.timestamp + 30 days); // let the liquidity index move
        uint256 zBal = IERC20(ZCTUSD).balanceOf(bob);

        vm.prank(bob);
        uint256 withdrawn = ZPOOL.withdraw(CTUSD, type(uint256).max, bob);

        emit log_named_decimal_uint("patched: bob zctUSD before withdraw(max)", zBal, 6);
        emit log_named_decimal_uint("patched: bob ctUSD withdrawn", withdrawn, 6);
        assertGe(withdrawn, 12_345_678_901 - 1, "principal returned");
        assertApproxEqAbs(withdrawn, zBal, 1, "whole balance withdrawn");
        assertEq(IScaledAToken(ZCTUSD).scaledBalanceOf(bob), 0, "no scaled dust left");
        assertEq(IERC20(CTUSD).balanceOf(bob), withdrawn, "underlying received");
    }
}
