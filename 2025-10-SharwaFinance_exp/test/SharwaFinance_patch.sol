// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "../interface.sol";
import {
    AttackContract,
    TradeRouter,
    ISupplyTokenPool,
    IMarginTradingRouter,
    IMarginAccountManager,
    IERC721Receiver
} from "./SharwaFinance_exp.sol";

// Patch verification for the Sharwa Finance (Oct 2025) close-into-a-crashed-pool exploit.
//
// The fix (patch/fix.diff): UniswapModuleWithChainlink.swapInput() raises the caller's
// amountOutMinimum (0 on every close path) to the Chainlink value of amountIn minus 2%.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-10-SharwaFinance_exp --match-path test/SharwaFinance_patch.sol -vv

interface ISharwaLiquidityPool {
    function getDebtWithAccruedInterest(uint256 marginAccountID) external view returns (uint256);
}

interface ISharwaMarginAccount {
    function getErc20ByContract(uint256 marginAccountID, address token) external view returns (uint256);
}

interface IChainlinkModule {
    function getPositionValue(uint256 amountIn) external returns (uint256);
}

address constant USDC_ADDR = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
address constant WBTC_ADDR = 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f;
address constant MORPHO = 0x6c247b1F6182318877311737BaC0844bAa518F5e;
address constant MARGIN_ACCOUNT_MANAGER = 0x7E859C254F431e566DaaB65f49b2449Aa826E395;
address constant SF_LP_USDC = 0x02434cD23972C82FbAbf610D157b41bFB45A45a3;
address constant MARGIN_TRADING_ROUTER = 0x35CB6a3b4963DaE3CB7465c954DDFBE0cd13eb2b;
address constant TRADE_ROUTER = 0xd3fdE5AF30DA1F394d6e0D361B552648D0dff797;
address constant V3_ROUTER = 0xE592427A0AEce92De3Edee1F18E0157C05861564;
address constant MARGIN_ACCOUNT = 0x5c479762C8Fe57B6D874893a4B4932B40F612580;
// WBTC -> USDC swap module (the patched contract).
address constant WBTC_USDC_MODULE = 0x96fef070F845440C6df3DBA28E72c2844470C9bD;

/// An honest trader: the same open as the attack (pool top-up, 2,200 USDC collateral,
/// 0.362 WBTC long) paid with its own USDC instead of a flash loan, then a normal close
/// at the market price, without crashing the pool first.
contract HonestTrader is IERC721Receiver {
    uint256 public marginAccountID;

    function open() external {
        IERC20 usdc = IERC20(USDC_ADDR);
        marginAccountID = IMarginAccountManager(MARGIN_ACCOUNT_MANAGER).createMarginAccount();
        usdc.approve(SF_LP_USDC, 40_000_000_000);
        ISupplyTokenPool(SF_LP_USDC).provide(40_000_000_000);
        usdc.approve(MARGIN_TRADING_ROUTER, 2_200_000_000);
        IMarginTradingRouter(MARGIN_TRADING_ROUTER).provideERC20(marginAccountID, USDC_ADDR, 2_200_000_000);
        TradeRouter(TRADE_ROUTER).increaseLongPosition(marginAccountID, WBTC_ADDR, 36_200_000);
        ISupplyTokenPool(SF_LP_USDC).withdraw(ISupplyTokenPool(SF_LP_USDC).balanceOf(address(this)));
    }

    function close(uint256 amount) external {
        TradeRouter(TRADE_ROUTER).decreaseLongPosition(marginAccountID, WBTC_ADDR, amount);
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure override returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract SharwaFinancePatchTest is Test {
    uint256 constant BLOCK_TX1 = 391402008;
    uint256 constant BLOCK_TX2 = 391402389;
    uint256 constant POSITION = 36_200_000; // 0.362 WBTC
    uint256 constant CLOSE_AMOUNT = 36_199_999; // what the attack sells on close
    string constant PATCHED_RUNTIME = "patch/runtime/0x96fef070f845440c6df3dba28e72c2844470c9bd.hex";

    IERC20 constant USDC_TOKEN = IERC20(USDC_ADDR);
    IERC20 constant WBTC_TOKEN = IERC20(WBTC_ADDR);
    ISharwaLiquidityPool constant POOL = ISharwaLiquidityPool(SF_LP_USDC);
    ISharwaMarginAccount constant ACCOUNTS = ISharwaMarginAccount(MARGIN_ACCOUNT);

    AttackContract attackcontract;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8547", BLOCK_TX1 - 1);
        vm.label(SF_LP_USDC, "SF-LP-USDC");
        vm.label(TRADE_ROUTER, "TradeRouter");
        vm.label(WBTC_USDC_MODULE, "UniswapModuleWithChainlink");
        vm.label(V3_ROUTER, "Uniswap V3: Router");
    }

    function _applyPatch() internal {
        vm.etch(WBTC_USDC_MODULE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's own attacker, deployed and funded exactly as test/SharwaFinance_exp.sol does.
    function _deployAttacker() internal {
        attackcontract = new AttackContract(
            MORPHO, USDC_ADDR, WBTC_ADDR, MARGIN_ACCOUNT_MANAGER, SF_LP_USDC,
            MARGIN_TRADING_ROUTER, TRADE_ROUTER, V3_ROUTER, address(this)
        );
        deal(USDC_ADDR, address(this), 2_201_000_000);
        USDC_TOKEN.approve(address(attackcontract), 2_201_000_000);
    }

    /// Control: on the original code the close repays only the crashed-pool proceeds.
    function test_vulnerable_closeLeavesBadDebt() public {
        _deployAttacker();
        attackcontract.attackTx1();
        uint256 id = attackcontract.marginAccountID();
        uint256 debtBefore = POOL.getDebtWithAccruedInterest(id);
        vm.roll(BLOCK_TX2 - 1);
        attackcontract.attackTx2();

        uint256 debtAfter = POOL.getDebtWithAccruedInterest(id);
        uint256 profit = WBTC_TOKEN.balanceOf(address(attackcontract));
        emit log_named_decimal_uint("vulnerable: debt after open (USDC)", debtBefore, 6);
        emit log_named_decimal_uint("vulnerable: debt left after close (USDC)", debtAfter, 6);
        emit log_named_decimal_uint("vulnerable: repaid on close (USDC)", debtBefore - debtAfter, 6);
        emit log_named_decimal_uint("vulnerable: attacker profit (WBTC)", profit, 8);
        assertEq(profit, 9_359_054, "attacker keeps 0.09359054 WBTC");
        assertGt(debtAfter, 14_000_000_000, "over 14,000 USDC of debt left behind the sold position");
        assertLe(ACCOUNTS.getErc20ByContract(id, WBTC_ADDR), 1, "the position's WBTC is gone");
    }

    /// The patched module: the same close reverts and nothing is repaid at a discount.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        _deployAttacker();
        attackcontract.attackTx1();
        uint256 id = attackcontract.marginAccountID();
        uint256 debtBefore = POOL.getDebtWithAccruedInterest(id);
        uint256 poolUsdcBefore = USDC_TOKEN.balanceOf(SF_LP_USDC);
        vm.roll(BLOCK_TX2 - 1);

        vm.expectRevert(bytes("Too little received"));
        attackcontract.attackTx2();

        emit log_named_decimal_uint("patched: debt (USDC)", POOL.getDebtWithAccruedInterest(id), 6);
        emit log_named_decimal_uint("patched: position WBTC", ACCOUNTS.getErc20ByContract(id, WBTC_ADDR), 8);
        emit log_named_decimal_uint("patched: attacker WBTC", WBTC_TOKEN.balanceOf(address(attackcontract)), 8);
        assertEq(WBTC_TOKEN.balanceOf(address(attackcontract)), 0, "no WBTC profit");
        assertEq(POOL.getDebtWithAccruedInterest(id), debtBefore, "debt untouched");
        assertEq(ACCOUNTS.getErc20ByContract(id, WBTC_ADDR), POSITION, "position still holds its 0.362 WBTC");
        assertEq(USDC_TOKEN.balanceOf(SF_LP_USDC), poolUsdcBefore, "lending pool USDC unchanged");
    }

    /// The patch keeps closing working: an honest close at the market price passes the
    /// oracle floor and repays the debt with the full proceeds.
    function test_patched_honestCloseRepaysMarketValue() public {
        _applyPatch();
        HonestTrader trader = new HonestTrader();
        deal(USDC_ADDR, address(trader), 42_200_000_000);
        trader.open();
        uint256 id = trader.marginAccountID();
        uint256 debtBefore = POOL.getDebtWithAccruedInterest(id);
        assertEq(ACCOUNTS.getErc20ByContract(id, WBTC_ADDR), POSITION, "long opened");

        vm.roll(BLOCK_TX2 - 1);
        uint256 oracleValue = IChainlinkModule(WBTC_USDC_MODULE).getPositionValue(CLOSE_AMOUNT);
        trader.close(CLOSE_AMOUNT);

        uint256 debtAfter = POOL.getDebtWithAccruedInterest(id);
        uint256 repaid = debtBefore - debtAfter;
        emit log_named_decimal_uint("honest: debt after open (USDC)", debtBefore, 6);
        emit log_named_decimal_uint("honest: Chainlink value of WBTC sold (USDC)", oracleValue, 6);
        emit log_named_decimal_uint("honest: repaid on close (USDC)", repaid, 6);
        emit log_named_decimal_uint("honest: debt left (USDC)", debtAfter, 6);
        assertEq(ACCOUNTS.getErc20ByContract(id, WBTC_ADDR), POSITION - CLOSE_AMOUNT, "WBTC sold");
        assertGe(repaid, oracleValue * 98 / 100, "repaid at least the oracle floor");
        assertLt(debtAfter, 1_000_000_000, "almost all of the 39,953 USDC debt repaid");
    }
}
