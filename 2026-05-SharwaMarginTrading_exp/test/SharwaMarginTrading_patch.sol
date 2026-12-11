// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./SharwaMarginTrading_exp.sol";

// Patch verification for Sharwa Margin Trading (May 2026).
//
// The fix (patch/fix.diff): UniswapModuleBase.getInputPositionValue() and
// getOutputPositionValue() reject a Uniswap V3 quote that is more than 1% away from 1:1.
// The module (UniswapModuleWithoutChainlink) prices the pegged USDC.e -> USDC pair that
// HegicModule uses to value Hegic option collateral, so a quote far off the peg can only
// come from a manipulated pool. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/...) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// The attack is the unchanged SharwaMarginTradingExploit from test/SharwaMarginTrading_exp.sol.
//
// Run offline: _shared/run_poc.sh 2026-05-SharwaMarginTrading_exp --match-path test/SharwaMarginTrading_patch.sol -vv

interface IPricingModule {
    function getInputPositionValue(uint256 amountIn) external returns (uint256 amountOut);
}

interface IHegicModule {
    function getOptionValue(uint256 id) external returns (uint256 positionValue);
}

address constant UNISWAP_MODULE = 0x729Cf665C09Ef112c607290415a566fffa45826f;
address constant HEGIC_MODULE = 0x4059Bc52348DacBd7CFf353Ba76AF21392af19F5;

contract SharwaMarginTradingPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x729cf665c09ef112c607290415a566fffa45826f.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8547", 458_233_155);
        vm.label(ATTACKER, "Attacker");
        vm.label(UNISWAP_MODULE, "UniswapModuleWithoutChainlink");
        vm.label(HEGIC_MODULE, "HegicModule");
        vm.label(SHARWA_ROUTER, "Sharwa MarginTradingRouter");
    }

    function _applyPatch() internal {
        vm.etch(UNISWAP_MODULE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _poolBalances() internal view returns (uint256 usdc, uint256 weth, uint256 wbtc) {
        usdc = IERC20(USDC_TOKEN).balanceOf(ISharwaMarginAccount(MARGIN_ACCOUNT).tokenToLiquidityPool(USDC_TOKEN));
        weth = IERC20(WETH_TOKEN).balanceOf(ISharwaMarginAccount(MARGIN_ACCOUNT).tokenToLiquidityPool(WETH_TOKEN));
        wbtc = IERC20(WBTC_TOKEN).balanceOf(ISharwaMarginAccount(MARGIN_ACCOUNT).tokenToLiquidityPool(WBTC_TOKEN));
    }

    function _pushPool() internal {
        deal(USDC_TOKEN, address(this), 22_000e6);
        IERC20(USDC_TOKEN).approve(UNISWAP_V3_ROUTER, type(uint256).max);
        Uni_Router_V3(UNISWAP_V3_ROUTER).exactInputSingle(
            Uni_Router_V3.ExactInputSingleParams({
                tokenIn: USDC_TOKEN,
                tokenOut: USDC_E_TOKEN,
                fee: UNISWAP_FEE,
                recipient: address(this),
                deadline: block.timestamp,
                amountIn: 22_000e6,
                amountOutMinimum: 0,
                sqrtPriceLimitX96: 0
            })
        );
    }

    /// Control: the same 22,000 USDC push the exploit makes inflates the option's value
    /// on the original module (it is quoted straight off the pool's spot state).
    function test_vulnerable_pushInflatesOptionValue() public {
        uint256 quoteBefore = IPricingModule(UNISWAP_MODULE).getInputPositionValue(1e6);
        uint256 valueBefore = IHegicModule(HEGIC_MODULE).getOptionValue(HEGIC_OPTION_ID);
        _pushPool();
        uint256 quoteAfter = IPricingModule(UNISWAP_MODULE).getInputPositionValue(1e6);
        uint256 valueAfter = IHegicModule(HEGIC_MODULE).getOptionValue(HEGIC_OPTION_ID);
        emit log_named_decimal_uint("vulnerable: quote for 1 USDC.e before push", quoteBefore, 6);
        emit log_named_decimal_uint("vulnerable: quote for 1 USDC.e after push", quoteAfter, 6);
        emit log_named_decimal_uint("vulnerable: option value before push (USDC)", valueBefore, 6);
        emit log_named_decimal_uint("vulnerable: option value after push (USDC)", valueAfter, 6);
        assertGt(valueAfter, valueBefore * 1000, "the push should inflate the option value");
    }

    /// Control: the original module lets the attacker walk away with > 32K USDC.
    function test_vulnerable_overBorrowDrainsPools() public {
        (uint256 usdc0, uint256 weth0, uint256 wbtc0) = _poolBalances();
        uint256 before = IERC20(USDC_TOKEN).balanceOf(ATTACKER);
        SharwaMarginTradingExploit exploit = new SharwaMarginTradingExploit(ATTACKER);
        vm.prank(ATTACKER);
        IERC721(HEGIC_POSITIONS_MANAGER).safeTransferFrom(ATTACKER, address(exploit), HEGIC_OPTION_ID);
        uint256 profit = IERC20(USDC_TOKEN).balanceOf(ATTACKER) - before;
        (uint256 usdc1, uint256 weth1, uint256 wbtc1) = _poolBalances();
        emit log_named_decimal_uint("vulnerable: attacker USDC profit", profit, 6);
        emit log_named_decimal_uint("vulnerable: USDC pool lost", usdc0 - usdc1, 6);
        emit log_named_decimal_uint("vulnerable: WETH pool lost", weth0 - weth1, 18);
        emit log_named_decimal_uint("vulnerable: WBTC pool lost", wbtc0 - wbtc1, 8);
        assertGt(profit, 32_000e6, "vulnerable module should let the attacker profit");
    }

    /// The same attack against the patched module. Every borrow probe of the exploit's
    /// binary search now values the option off the pushed pool, and that valuation reverts
    /// with "UniswapModule: quote deviates from peg"; the probe catches it, so the search
    /// concludes that nothing can be borrowed and the exploit's final borrow(0) is rejected by
    /// Sharwa. The whole transaction unwinds and no lending pool loses anything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 usdc0, uint256 weth0, uint256 wbtc0) = _poolBalances();
        uint256 before = IERC20(USDC_TOKEN).balanceOf(ATTACKER);
        SharwaMarginTradingExploit exploit = new SharwaMarginTradingExploit(ATTACKER);

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("Amount must be greater than 0!"));
        IERC721(HEGIC_POSITIONS_MANAGER).safeTransferFrom(ATTACKER, address(exploit), HEGIC_OPTION_ID);

        (uint256 usdc1, uint256 weth1, uint256 wbtc1) = _poolBalances();
        emit log_named_decimal_uint("patched: attacker USDC profit", IERC20(USDC_TOKEN).balanceOf(ATTACKER) - before, 6);
        emit log_named_decimal_uint("patched: USDC pool balance", usdc1, 6);
        assertEq(IERC20(USDC_TOKEN).balanceOf(ATTACKER), before, "attacker gains nothing");
        assertEq(usdc1, usdc0, "USDC pool untouched");
        assertEq(weth1, weth0, "WETH pool untouched");
        assertEq(wbtc1, wbtc0, "WBTC pool untouched");
        assertEq(IERC721(HEGIC_POSITIONS_MANAGER).ownerOf(HEGIC_OPTION_ID), ATTACKER, "option never left the attacker");
    }

    /// What each borrow probe hits: after the same 22,000 USDC push, valuing the option
    /// (Sharwa's margin-ratio check calls exactly this) reverts on the patched module.
    function test_patched_pushedValuationReverts() public {
        _applyPatch();
        _pushPool();
        vm.expectRevert(bytes("UniswapModule: quote deviates from peg"));
        IHegicModule(HEGIC_MODULE).getOptionValue(HEGIC_OPTION_ID);
    }

    /// On an unmanipulated pool the patched module returns exactly the original quote and
    /// option value (the bound is far from the pool's ~0.99 rate).
    function test_patched_honestQuoteUnchanged() public {
        uint256 quoteOrig = IPricingModule(UNISWAP_MODULE).getInputPositionValue(1e6);
        uint256 valueOrig = IHegicModule(HEGIC_MODULE).getOptionValue(HEGIC_OPTION_ID);
        _applyPatch();
        uint256 quotePatched = IPricingModule(UNISWAP_MODULE).getInputPositionValue(1e6);
        uint256 valuePatched = IHegicModule(HEGIC_MODULE).getOptionValue(HEGIC_OPTION_ID);
        emit log_named_decimal_uint("patched: quote for 1 USDC.e", quotePatched, 6);
        emit log_named_decimal_uint("patched: option value (USDC)", valuePatched, 6);
        assertEq(quotePatched, quoteOrig, "same quote as the original module");
        assertEq(valuePatched, valueOrig, "same option value as the original module");
        assertGt(valuePatched, 0, "the option has a value");
    }

    /// An honest holder can still post the option and borrow against its fair value; the
    /// margin-ratio check still binds at that value.
    function test_patched_honestDepositAndBorrow() public {
        _applyPatch();
        uint256 fair = IHegicModule(HEGIC_MODULE).getOptionValue(HEGIC_OPTION_ID);
        uint256 amount = (fair * 1e5) / 1.2e5; // ratio 1.2, above redCoeff 1.05
        uint256 before = IERC20(USDC_TOKEN).balanceOf(ATTACKER);

        vm.startPrank(ATTACKER);
        uint256 id = IMarginAccountManager(MARGIN_ACCOUNT_MANAGER).createMarginAccount();
        IERC721(HEGIC_POSITIONS_MANAGER).approve(SHARWA_ROUTER, HEGIC_OPTION_ID);
        ISharwaMarginRouter(SHARWA_ROUTER).provideERC721(id, HEGIC_POSITIONS_MANAGER, HEGIC_OPTION_ID);
        ISharwaMarginRouter(SHARWA_ROUTER).borrow(id, USDC_TOKEN, amount);
        ISharwaMarginRouter(SHARWA_ROUTER).withdrawERC20(id, USDC_TOKEN, amount);

        // A second loan of the same size would push the ratio below redCoeff.
        ISharwaMarginRouter(SHARWA_ROUTER).borrow(id, USDC_TOKEN, amount);
        vm.expectRevert(bytes("Operation rejected due to insufficient margin account ratio"));
        ISharwaMarginRouter(SHARWA_ROUTER).withdrawERC20(id, USDC_TOKEN, amount);
        vm.stopPrank();

        emit log_named_decimal_uint("patched: fair option value (USDC)", fair, 6);
        emit log_named_decimal_uint("patched: borrowed and withdrawn (USDC)", amount, 6);
        assertEq(IERC20(USDC_TOKEN).balanceOf(ATTACKER), before + amount, "honest loan paid out");
    }
}
