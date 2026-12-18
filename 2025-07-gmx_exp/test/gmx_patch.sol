// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.22;

import "forge-std/Test.sol";
import "./gmx_exp.sol";

// Patch verification for the GMX v1 GLP drain (Arbitrum, July 2025).
//
// PositionManager.executeDecreaseOrder opens the Vault's leverage window
// (Timelock.enableLeverage), calls OrderBook.executeDecreaseOrder, and closes it again.
// Inside, OrderBook unwrapped the released WETH collateral and paid it with
// `sendValue` (all remaining gas) to the order's account. A contract account re-entered
// from its fallback() and called Vault.increasePosition directly while leverage was
// still enabled, bypassing ShortsTracker, which corrupted the BTC global short average
// price that GLP's AUM is priced from.
//
// The patch (patch/src/contracts/core/OrderBook.sol) pays that collateral with the
// 2300-gas stipend and falls back to WETH when the account cannot take ETH within it,
// so no account code can call back into GMX during the window. The test etches the
// patched OrderBook runtime (patch/runtime/<address>.hex, compiled by
// patch/build-runtime.py with the settings that reproduce the on-chain bytecode) and
// replays the PoC's own exploit contract (ContractTest from test/gmx_exp.sol).
//
// Run: _shared/run_poc.sh 2025-07-gmx_exp --match-path test/gmx_patch.sol -vv

interface IGmxVaultView {
    function globalShortSizes(address _token) external view returns (uint256);
}

/// A trader account (e.g. a smart-contract wallet) whose receive() needs more than 2300 gas.
contract GasHungryTrader {
    uint256 public ethReceipts;

    function exec(address target, uint256 value, bytes calldata data) external returns (bytes memory) {
        (bool ok, bytes memory ret) = target.call{value: value}(data);
        require(ok, "GasHungryTrader: exec failed");
        return ret;
    }

    receive() external payable {
        ethReceipts += 1; // a storage write: more than the 2300-gas stipend allows
    }
}

contract GmxPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x09f77e8a13de9a35a7231028187e9fd5db8a2acb.hex";

    address constant ORDER_BOOK = 0x09f77E8A13De9a35a7231028187e9fD5DB8a2ACB;
    address constant VAULT = 0x489ee077994B6658eAfA855C308275EAd8097C4A;
    address constant ROUTER = 0xaBBc5F99639c9B6bCb58544ddf04EFA6802F4064;
    address constant POSITION_MANAGER = 0x75E42e6f01baf1D6022bEa862A28774a9f8a4A0C;
    address constant POSITION_ROUTER = 0xb87a436B93fFE9D75c5cFA7bAcFff96430b09868;
    address constant GLP_MANAGER = 0x3963FfC9dff443c2A94f21b129D429891E32ec18;
    address constant REWARD_ROUTER_V2 = 0xB95DB5B167D75e6d04227CfFFA61069348d271F5;
    address constant ORDER_BOOK_KEEPER = 0xd4266F8F82F7405429EE18559e548979D49160F3;

    address constant WETH = 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1;
    address constant BTC = 0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f;
    address constant USDC = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831;
    address constant FRAX = 0x17FC002b466eEc40DaE837Fc4bE5c67993ddBd6F;

    address[9] TOKENS = [
        WETH,
        BTC,
        USDC,
        0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8, // USDC.e ("usde" in the PoC)
        0xf97f4df75117a78c1A5a0DBb814Af92458539FB4, // LINK
        0xFa7F8980b0f1E64A2062791cc3b0871572f1F7f0, // UNI
        0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9, // USDT
        FRAX,
        0xDA10009cBd5D07dd0CeCc66161FC93D7c9000da1 // DAI
    ];

    ContractTest attacker;

    function setUp() public {
        // Same fork as test/gmx_exp.sol (Arbitrum, the block before the attack).
        vm.createSelectFork("http://127.0.0.1:8547", 355878385 - 1);
        vm.label(ORDER_BOOK, "OrderBook");
        vm.label(VAULT, "Vault");
        vm.label(POSITION_MANAGER, "PositionManager");
    }

    function _applyPatch() internal {
        vm.etch(ORDER_BOOK, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Deploy the PoC's own exploit contract and give it what ContractTest.setUp() gives it.
    function _deployAttacker() internal {
        attacker = new ContractTest();
        vm.label(address(attacker), "Exploit (ContractTest)");
        deal(USDC, address(attacker), 3001000000);
        vm.deal(address(attacker), 2 ether);
        vm.startPrank(address(attacker));
        IGMXRouter(ROUTER).approvePlugin(ORDER_BOOK);
        IGMXRouter(ROUTER).approvePlugin(POSITION_ROUTER);
        IERC20(USDC).approve(REWARD_ROUTER_V2, type(uint256).max);
        IERC20(USDC).approve(GLP_MANAGER, type(uint256).max);
        IERC20(FRAX).approve(REWARD_ROUTER_V2, type(uint256).max);
        IERC20(FRAX).approve(GLP_MANAGER, type(uint256).max);
        vm.stopPrank();
    }

    function _vaultBalances() internal view returns (uint256[9] memory b) {
        for (uint256 i; i < 9; i++) b[i] = IERC20(TOKENS[i]).balanceOf(VAULT);
    }

    function _btcAverage() internal view returns (uint256) {
        return IGMXGlpManager(GLP_MANAGER).getGlobalShortAveragePrice(BTC);
    }

    // ---------------------------------------------------------------- control

    /// The PoC's full attack on the original OrderBook: the BTC average short price is
    /// crushed and the Vault is drained.
    function test_vulnerable_drainsVault() public {
        _deployAttacker();
        uint256 avgBefore = _btcAverage();
        uint256[9] memory before = _vaultBalances();

        attacker.testExploit();

        uint256 avgAfter = _btcAverage();
        uint256[9] memory afterB = _vaultBalances();
        uint256 profitUsdc = IERC20(USDC).balanceOf(address(attacker)) - 3001000000;
        emit log_named_uint("BTC global short average before (1e30 USD)", avgBefore);
        emit log_named_uint("BTC global short average after  (1e30 USD)", avgAfter);
        emit log_named_decimal_uint("attacker USDC profit", profitUsdc, 6);
        emit log_named_decimal_uint("vault USDC drained", before[2] - afterB[2], 6);
        emit log_named_decimal_uint("vault WETH drained", before[0] - afterB[0], 18);
        emit log_named_decimal_uint("vault FRAX drained", before[7] - afterB[7], 18);

        assertLt(avgAfter, avgBefore / 50, "average short price crushed");
        assertGt(profitUsdc, 9_500_000e6, "attacker nets > 9.5M USDC");
        assertGt(before[0] - afterB[0], 3_000 ether, "vault loses > 3,000 WETH");
        assertGt(before[7] - afterB[7], 9_000_000 ether, "vault loses > 9M FRAX");
    }

    // ---------------------------------------------------------------- patched

    /// The same exploit contract and the same call sequence against the patched OrderBook.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        _deployAttacker();
        uint256 avgBefore = _btcAverage();
        uint256 btcShortsBefore = IGmxVaultView(VAULT).globalShortSizes(BTC);
        uint256[9] memory before = _vaultBalances();

        // testExploit(), step by step
        for (uint256 i; i < 2; i++) {
            attacker.createOpenETHPosition();
            attacker.keeperExecuteOpenETHPosition();
        }
        attacker.createCloseETHPosition();
        uint256 attackerEth = address(attacker).balance;
        uint256 attackerWeth = IERC20(WETH).balanceOf(address(attacker));

        // Round 1: the keeper executes the decrease order. On the original code the ETH
        // payout runs the exploit's fallback(), which opens a BTC short straight on the Vault.
        attacker.keeperExecuteCloseETHPosition();

        assertEq(IGmxVaultView(VAULT).globalShortSizes(BTC), btcShortsBefore, "no BTC short opened during the window");
        assertEq(_btcAverage(), avgBefore, "BTC average short price untouched");
        assertEq(address(attacker).balance, attackerEth, "no ETH reached the exploit's fallback");
        uint256 paidWeth = IERC20(WETH).balanceOf(address(attacker)) - attackerWeth;
        assertGt(paidWeth, 0, "released collateral paid as WETH instead");
        emit log_named_decimal_uint("collateral paid to the exploit as WETH", paidWeth, 18);

        // The price round executes nothing of the attacker's (fallback() never queued a
        // BTC decrease), so gmxPositionCallback never queues the next ETH decrease order.
        attacker.keeperExecuteCloseBTCPosition();
        assertEq(IGMXOrderBook(ORDER_BOOK).decreaseOrdersIndex(address(attacker)), 1, "no new decrease order queued");
        // The next round targets an order that no longer exists (index 0 was executed and
        // deleted); PositionManager reads its zeroed index token and the price lookup reverts.
        vm.expectRevert(bytes("VaultPriceFeed: invalid price feed"));
        attacker.keeperExecuteCloseETHPosition();

        // Nothing drained: every Vault balance is at least what it was (it only gained the
        // exploit's ETH-long collateral and fees), and the exploit made no profit.
        uint256[9] memory afterB = _vaultBalances();
        for (uint256 i; i < 9; i++) assertGe(afterB[i], before[i], "vault balance not reduced");
        assertEq(IERC20(USDC).balanceOf(address(attacker)), 3001000000, "attacker USDC unchanged");
        assertEq(_btcAverage(), avgBefore, "BTC average short price still untouched");
        emit log_named_uint("BTC global short average (1e30 USD), unchanged", _btcAverage());
    }

    /// An ordinary EOA trader still opens an ETH long and gets native ETH back from a
    /// decrease order, for exactly the collateral the OrderBook released.
    function test_patched_eoaTraderClosesLongForEth() public {
        _applyPatch();
        address trader = makeAddr("trader");
        vm.deal(trader, 1 ether);
        uint256 fee = IGMXOrderBook(ORDER_BOOK).minExecutionFee() * 3;

        vm.startPrank(trader);
        IGMXRouter(ROUTER).approvePlugin(ORDER_BOOK);
        _openEthLong();
        vm.stopPrank();
        _keeperExecuteIncrease(trader);

        (uint256 size, uint256 collateral,,,,,,) =
            IGMXVault(VAULT).getPosition(trader, WETH, WETH, true);
        assertGt(size, 0, "position opened");

        vm.prank(trader);
        IGMXOrderBook(ORDER_BOOK).createDecreaseOrder{value: fee}(WETH, size / 2, WETH, collateral / 2, true, 1500e30, true);

        uint256 traderEth = trader.balance;
        uint256 vaultWeth = IERC20(WETH).balanceOf(VAULT);
        uint256 orderBookWeth = IERC20(WETH).balanceOf(ORDER_BOOK);
        _keeperExecuteDecrease(trader);

        uint256 released = vaultWeth - IERC20(WETH).balanceOf(VAULT); // collateral the Vault sent to the OrderBook
        assertEq(IERC20(WETH).balanceOf(ORDER_BOOK), orderBookWeth - fee, "OrderBook keeps nothing but pays the keeper fee");
        assertGt(released, 0, "collateral released");
        assertEq(trader.balance - traderEth, released, "trader receives the released collateral in ETH");
        assertEq(IERC20(WETH).balanceOf(trader), 0, "no WETH fallback for an EOA");
        (uint256 sizeAfter,,,,,,,) = IGMXVault(VAULT).getPosition(trader, WETH, WETH, true);
        assertEq(sizeAfter, size - size / 2, "position halved");
        emit log_named_decimal_uint("ETH paid to the EOA trader", released, 18);
    }

    /// A contract account that cannot take ETH within 2300 gas is paid WETH: the decrease
    /// order still executes and nothing stays behind in the OrderBook.
    function test_patched_contractAccountPaidInWeth() public {
        _applyPatch();
        GasHungryTrader trader = new GasHungryTrader();
        vm.deal(address(trader), 1 ether);
        uint256 fee = IGMXOrderBook(ORDER_BOOK).minExecutionFee() * 3;

        trader.exec(ROUTER, 0, abi.encodeCall(IGMXRouter.approvePlugin, (ORDER_BOOK)));
        address[] memory path = new address[](1);
        path[0] = WETH;
        trader.exec(
            ORDER_BOOK,
            0.1 ether + fee,
            abi.encodeCall(
                IGMXOrderBook.createIncreaseOrder,
                (path, 0.1 ether, WETH, 0, 531064e27, WETH, true, 1500e30, true, fee, true)
            )
        );
        _keeperExecuteIncrease(address(trader));

        (uint256 size, uint256 collateral,,,,,,) =
            IGMXVault(VAULT).getPosition(address(trader), WETH, WETH, true);
        trader.exec(
            ORDER_BOOK,
            fee,
            abi.encodeCall(IGMXOrderBook.createDecreaseOrder, (WETH, size / 2, WETH, collateral / 2, true, 1500e30, true))
        );

        uint256 traderEth = address(trader).balance;
        uint256 vaultWeth = IERC20(WETH).balanceOf(VAULT);
        uint256 orderBookWeth = IERC20(WETH).balanceOf(ORDER_BOOK);
        _keeperExecuteDecrease(address(trader));

        uint256 released = vaultWeth - IERC20(WETH).balanceOf(VAULT); // collateral the Vault sent to the OrderBook
        assertEq(IERC20(WETH).balanceOf(ORDER_BOOK), orderBookWeth - fee, "OrderBook keeps nothing but pays the keeper fee");
        assertGt(released, 0, "collateral released");
        assertEq(IERC20(WETH).balanceOf(address(trader)), released, "trader receives the collateral as WETH");
        assertEq(address(trader).balance, traderEth, "no ETH sent");
        assertEq(trader.ethReceipts(), 0, "receive() never ran");
        assertEq(ORDER_BOOK.balance, 0, "no ETH left in the OrderBook");
        emit log_named_decimal_uint("WETH paid to the contract trader", released, 18);
    }

    // ---------------------------------------------------------------- helpers

    function _openEthLong() internal {
        address[] memory path = new address[](1);
        path[0] = WETH;
        uint256 fee = IGMXOrderBook(ORDER_BOOK).minExecutionFee() * 3;
        // same order as ContractTest.createOpenETHPosition(): 0.1 ETH at ~2x
        IGMXOrderBook(ORDER_BOOK).createIncreaseOrder{value: 0.1 ether + fee}(
            path, 0.1 ether, WETH, 0, 531064e27, WETH, true, 1500e30, true, fee, true
        );
    }

    function _keeperExecuteIncrease(address account) internal {
        uint256 idx = IGMXOrderBook(ORDER_BOOK).increaseOrdersIndex(account) - 1;
        vm.prank(ORDER_BOOK_KEEPER);
        IGMXPositionManager(POSITION_MANAGER).executeIncreaseOrder(account, idx, payable(ORDER_BOOK_KEEPER));
    }

    function _keeperExecuteDecrease(address account) internal {
        uint256 idx = IGMXOrderBook(ORDER_BOOK).decreaseOrdersIndex(account) - 1;
        vm.prank(ORDER_BOOK_KEEPER);
        IGMXPositionManager(POSITION_MANAGER).executeDecreaseOrder(account, idx, payable(ORDER_BOOK_KEEPER));
    }
}
