// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {BTC20PresaleExploit} from "./2023-08-BTC20.sol";

// Patch verification for the BTC20 / 24Pixels presale (Aug 2023) spot-price manipulation.
//
// The fix (patch/fix.diff): PresaleV4.fetchPrice() still quotes getAmountsIn() from the
// BTC20/WETH Uniswap V2 pair, but reverts with "price moved this block" when the pair's
// reserves were last written in the current block. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain implementation's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// It is etched over the implementation 0xdb0618e0... that the presale proxy delegatecalls.
//
// Run offline: _shared/run_poc.sh 2023-08-BTC20_exp --match-path test/BTC20_patch.sol -vv

interface IPresale {
    function directTotalTokensSold() external view returns (uint256);
    function maxTokensToSell() external view returns (uint256);
    function paymentWallet() external view returns (address);
    function percent() external view returns (uint256);
    function fetchPrice(uint256 amountOut) external view returns (uint256);
    function buyWithEthDynamic(uint256 amount) external payable returns (bool);
}

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IWETH9 {
    function deposit() external payable;
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IV2Router {
    function getAmountsIn(uint256 amountOut, address[] calldata path) external view returns (uint256[] memory);
    function swapExactTokensForTokens(uint256, uint256, address[] calldata, address, uint256)
        external
        returns (uint256[] memory);
}

contract BTC20PatchTest is Test {
    IPresale constant PRESALE = IPresale(0x1F006F43f57C45Ceb3659E543352b4FAe4662dF7); // proxy
    address constant PRESALE_IMPL = 0xDb0618E0B850CAb3F756d030398bE22929226d5c;
    IToken constant BTC20 = IToken(0xE86DF1970055e9CaEe93Dae9B7D5fD71595d0e18);
    IWETH9 constant WETH = IWETH9(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IV2Router constant ROUTER = IV2Router(0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D);

    string constant PATCHED_RUNTIME = "patch/runtime/0xdb0618e0b850cab3f756d030398be22929226d5c.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 17_949_215 - 1);
        vm.label(address(PRESALE), "PresaleV4 proxy");
        vm.label(PRESALE_IMPL, "PresaleV4 impl");
        vm.label(address(BTC20), "BTC20");
        vm.label(address(WETH), "WETH");
    }

    function _applyPatch() internal {
        vm.etch(PRESALE_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The Playground's synthetic exploit (same calls as test/BTC20_exp.sol), funded with the
    /// 300 ETH it sends to buyWithEthDynamic().
    function _deployExploit() internal returns (BTC20PresaleExploit exploit) {
        exploit = new BTC20PresaleExploit();
        vm.deal(address(exploit), 300 ether);
    }

    /// Control: on the original code the presale sells its remaining 62,516 BTC20 at the crashed price.
    function test_vulnerable_presaleSoldAtCrashedPrice() public {
        uint256 presaleBefore = BTC20.balanceOf(address(PRESALE));
        BTC20PresaleExploit exploit = _deployExploit();
        exploit.run();
        uint256 sold = presaleBefore - BTC20.balanceOf(address(PRESALE));
        emit log_named_decimal_uint("vulnerable: BTC20 sold by presale", sold, 18);
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", WETH.balanceOf(address(exploit)), 18);
        assertEq(sold, 62_516 ether, "presale sold the whole remaining allotment");
        assertEq(PRESALE.directTotalTokensSold(), 100_000);
        assertGt(WETH.balanceOf(address(exploit)), 5 ether, "attacker profits");
    }

    /// Same attack against the patched code: the manipulated quote is refused, nothing is sold.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 presaleBefore = BTC20.balanceOf(address(PRESALE));
        uint256 soldBefore = PRESALE.directTotalTokensSold();
        BTC20PresaleExploit exploit = _deployExploit();

        vm.expectRevert(bytes("price moved this block"));
        exploit.run();

        emit log_named_decimal_uint("patched: presale BTC20 after", BTC20.balanceOf(address(PRESALE)), 18);
        emit log_named_decimal_uint("patched: attacker WETH", WETH.balanceOf(address(exploit)), 18);
        assertEq(BTC20.balanceOf(address(PRESALE)), presaleBefore, "presale keeps its BTC20");
        assertEq(PRESALE.directTotalTokensSold(), soldBefore, "nothing sold");
        assertEq(WETH.balanceOf(address(exploit)), 0, "no profit");
        assertEq(BTC20.balanceOf(address(exploit)), 0, "no BTC20 for the attacker");
    }

    /// The same manipulation without flash loans: a BTC20 dump and a buy in the same block is refused.
    function test_patched_sameBlockSwapThenBuyReverts() public {
        _applyPatch();
        address whale = makeAddr("whale");
        deal(address(BTC20), whale, 120_000 ether);
        vm.deal(whale, 300 ether);
        vm.startPrank(whale);
        BTC20.approve(address(ROUTER), type(uint256).max);
        address[] memory path = new address[](2);
        (path[0], path[1]) = (address(BTC20), address(WETH));
        ROUTER.swapExactTokensForTokens(120_000 ether, 0, path, whale, block.timestamp);
        vm.expectRevert(bytes("price moved this block"));
        PRESALE.buyWithEthDynamic{value: 300 ether}(62_516);
        vm.stopPrank();
    }

    /// Functionality: an honest buyer pays the settled market price plus the presale markup.
    function test_patched_honestBuyAtSettledPrice() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.deal(alice, 20 ether);
        address wallet = PRESALE.paymentWallet();
        uint256 walletBefore = wallet.balance;
        uint256 presaleBefore = BTC20.balanceOf(address(PRESALE));

        address[] memory path = new address[](2);
        (path[0], path[1]) = (address(WETH), address(BTC20));
        uint256 quote = ROUTER.getAmountsIn(1_000 ether, path)[0];
        uint256 expected = quote + (quote * PRESALE.percent()) / 100;
        assertEq(PRESALE.fetchPrice(1_000 ether), expected, "fetchPrice = router quote + markup");

        vm.prank(alice);
        PRESALE.buyWithEthDynamic{value: 20 ether}(1_000);

        emit log_named_decimal_uint("honest buy: ETH paid for 1,000 BTC20", wallet.balance - walletBefore, 18);
        assertEq(BTC20.balanceOf(alice), 1_000 ether, "alice gets her tokens");
        assertEq(wallet.balance - walletBefore, expected, "payment wallet receives the price");
        assertEq(alice.balance, 20 ether - expected, "excess refunded");
        assertEq(presaleBefore - BTC20.balanceOf(address(PRESALE)), 1_000 ether);
    }

    /// Functionality: a trade in an earlier block does not block buying; the buy uses the new reserves.
    function test_patched_buyAfterSwapInEarlierBlock() public {
        _applyPatch();
        address bob = makeAddr("bob");
        vm.deal(bob, 10 ether);
        vm.startPrank(bob);
        WETH.deposit{value: 5 ether}();
        WETH.approve(address(ROUTER), type(uint256).max);
        address[] memory path = new address[](2);
        (path[0], path[1]) = (address(WETH), address(BTC20));
        ROUTER.swapExactTokensForTokens(5 ether, 0, path, bob, block.timestamp);
        vm.stopPrank();

        vm.expectRevert(bytes("price moved this block"));
        PRESALE.fetchPrice(1_000 ether);

        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);

        address alice = makeAddr("alice");
        vm.deal(alice, 20 ether);
        uint256 price = PRESALE.fetchPrice(1_000 ether);
        vm.prank(alice);
        PRESALE.buyWithEthDynamic{value: 20 ether}(1_000);
        emit log_named_decimal_uint("next-block buy: ETH paid for 1,000 BTC20", price, 18);
        assertEq(BTC20.balanceOf(alice), 1_000 ether, "alice gets her tokens");
        assertEq(alice.balance, 20 ether - price, "pays the quoted price");
    }
}
