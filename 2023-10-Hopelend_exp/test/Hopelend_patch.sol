// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./2023-10-Hopelend.sol";

// Patch verification for the HopeLend (Oct 2023) liquidity-index inflation + hToken rounding drain.
//
// The fix (patch/fix.diff): ScaledBalanceTokenBase gets two hooks for the scaled amount of a mint
// and of a burn (default: the old half-up rayDiv), and HToken overrides them so a supply mints
// floor(amount / index) shares and a withdrawal burns ceil(amount / index) shares, or exactly the
// whole balance when it withdraws the whole balance. patch/runtime/<HToken impl>.hex is the patched source
// compiled with the on-chain contract's exact compiler settings, immutables carried over; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the code the EVM Playground runs
// in "Patched" mode. Every HopeLend hToken proxy (hEthWBTC, WETH, USDT, USDC, HOPE, stHOPE)
// delegates to this one implementation.
//
// The attack is the synthetic exploit in test/2023-10-Hopelend.sol (the Playground's copy of
// test/Hopelend_exp.sol's call sequence), so both versions run the same code.
//
// Run: _shared/run_poc.sh 2023-10-Hopelend_exp --match-path test/Hopelend_patch.sol -vv

interface IHopeLendPoolView {
    function getReserveNormalizedIncome(address asset) external view returns (uint256);
}

interface IScaledBalance {
    function scaledBalanceOf(address user) external view returns (uint256);
    function balanceOf(address user) external view returns (uint256);
}

contract HopelendPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x1c2220437b068a8c124ac1d158f7f786fbea701e.hex";
    address constant HTOKEN_IMPL = 0x1c2220437B068A8C124AC1d158f7F786fbeA701e;

    address constant POOL = 0x53FbcADa1201A465740F2d64eCdF6FAC425f9030;
    IERC20 constant WBTC_ = IERC20(0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599);
    IERC20 constant WETH_ = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IERC20 constant USDC_ = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    address constant hEthWBTC = 0x25126F207Db7dC427415eA640ce0187767403907;
    address constant hWETH = 0x396856F04836AaEba30311E2903B43E565a4323E;
    address constant hUSDT = 0x6090F36F979bb221e71d5667afC3Bb445551B749;
    address constant hUSDC = 0x5dd30eDdcFfb7Dc18136501cE21E408243303572;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 18_377_041);
        vm.label(POOL, "HopeLend Pool");
        vm.label(hEthWBTC, "hEthWBTC");
        vm.label(HTOKEN_IMPL, "HToken impl");
    }

    function _applyPatch() internal {
        vm.etch(HTOKEN_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the original hToken code is drained by the same exploit at the same fork block.
    function test_vulnerable_drainsHopeLendMarkets() public {
        uint256 wethBefore = WETH_.balanceOf(hWETH);
        HopelendLiquidityIndexExploit exploit = new HopelendLiquidityIndexExploit();
        exploit.attack();
        emit log_named_decimal_uint("vulnerable: exploit ETH profit", address(exploit).balance, 18);
        emit log_named_decimal_uint("vulnerable: WETH taken from the WETH hToken", wethBefore - WETH_.balanceOf(hWETH), 18);
        emit log_named_decimal_uint("vulnerable: WBTC left in hEthWBTC", WBTC_.balanceOf(hEthWBTC), 8);
        assertGt(address(exploit).balance, 250 ether, "vulnerable HopeLend should be drained");
        assertEq(WETH_.balanceOf(hWETH), 0, "the WETH market is emptied");
    }

    /// The patched hToken: the same attack reverts with error 35 (health factor below the
    /// liquidation threshold) and no market loses anything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 wbtcBefore = WBTC_.balanceOf(hEthWBTC);
        uint256 wethBefore = WETH_.balanceOf(hWETH);
        uint256 usdtBefore = IERC20(0xdAC17F958D2ee523a2206206994597C13D831ec7).balanceOf(hUSDT);
        uint256 usdcBefore = USDC_.balanceOf(hUSDC);

        HopelendLiquidityIndexExploit exploit = new HopelendLiquidityIndexExploit();
        vm.expectRevert(bytes("35"));
        exploit.attack();

        emit log_named_decimal_uint("patched: exploit ETH", address(exploit).balance, 18);
        emit log_named_decimal_uint("patched: WETH in the WETH hToken", WETH_.balanceOf(hWETH), 18);
        assertEq(address(exploit).balance, 0, "no profit");
        assertEq(WBTC_.balanceOf(hEthWBTC), wbtcBefore, "hEthWBTC keeps its WBTC");
        assertEq(WETH_.balanceOf(hWETH), wethBefore, "WETH market keeps its WETH");
        assertEq(IERC20(0xdAC17F958D2ee523a2206206994597C13D831ec7).balanceOf(hUSDT), usdtBefore, "USDT market intact");
        assertEq(USDC_.balanceOf(hUSDC), usdcBefore, "USDC market intact");
    }

    /// Honest use of a market whose index is above RAY (USDC): supply, partial withdraw and
    /// withdraw-all still work on the patched hToken, and the user gets back what was supplied
    /// to within 1 wei of rounding, never more.
    function test_patched_supplyAndWithdrawStillWork() public {
        _applyPatch();
        address user = makeAddr("user");
        uint256 amount = 1_000_000_007; // 1,000.000007 USDC
        deal(address(USDC_), user, amount);
        uint256 index = IHopeLendPoolView(POOL).getReserveNormalizedIncome(address(USDC_));
        emit log_named_uint("USDC liquidity index", index);
        assertGt(index, 1e27, "USDC index has grown");

        vm.startPrank(user);
        USDC_.approve(POOL, type(uint256).max);
        IHopeLendPool(POOL).deposit(address(USDC_), amount, user, 0);
        uint256 shares = IScaledBalance(hUSDC).scaledBalanceOf(user);
        assertEq(shares, (amount * 1e27) / index, "supply mints floor(amount / index) shares");
        uint256 bal = IScaledBalance(hUSDC).balanceOf(user);
        assertLe(bal, amount, "balance never exceeds the deposit");
        assertGe(bal + 2, amount, "balance within rounding of the deposit");

        IHopeLendPool(POOL).withdraw(address(USDC_), 400_000_000, user);
        assertEq(USDC_.balanceOf(user), 400_000_000, "partial withdrawal pays the exact amount");
        IHopeLendPool(POOL).withdraw(address(USDC_), type(uint256).max, user);
        vm.stopPrank();

        emit log_named_uint("USDC supplied", amount);
        emit log_named_uint("USDC withdrawn", USDC_.balanceOf(user));
        assertEq(IScaledBalance(hUSDC).scaledBalanceOf(user), 0, "withdraw-all burns every share");
        assertLe(USDC_.balanceOf(user), amount, "never more than supplied");
        assertGe(USDC_.balanceOf(user) + 2, amount, "within rounding of what was supplied");
    }
}
