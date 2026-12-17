// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./2023-10-DePayRouter.sol"; // DePayRouterDrain (the attack) + IDepayRouterV1 + interface.sol

// Patch verification for the DePayRouterV1 drain (Ethereum, October 2023).
//
// The fix (patch/fix.diff): route() snapshots the router's balance of the INPUT token
// path[0] as well as the output token path[last] before the payment, and after the
// plugins have run requires neither balance to have dropped (the same _ensureBalance
// check the router already ran on the output token). This is the post-condition DePay's
// own successor router, DePayRouterV2, applies in _validatePostConditions().
//
// patch/runtime/<address>.hex is the patched source (patch/src/DePayRouterV1.sol)
// compiled with the on-chain contract's exact compiler settings (the original source
// reproduces the deployed bytecode), immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2023-10-DePayRouter_exp --match-path test/DePayRouter_patch.sol -vv

contract DePayRouterPatchTest is Test {
    IUSDC constant USDC_T = IUSDC(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IWETH constant WETH_T = IWETH(payable(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2));
    IUniswapV2Router constant UNI_ROUTER = IUniswapV2Router(payable(0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D));
    IDepayRouterV1 constant ROUTER = IDepayRouterV1(0xae60aC8e69414C2Dc362D0e6a03af643d1D85b92);
    address constant UNI_PLUGIN = 0xe04b08Dfc6CaA0F4Ec523a3Ae283Ece7efE00019; // approved swap plugin
    address constant ETH = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE; // DePay's ETH marker
    string constant PATCHED_RUNTIME = "patch/runtime/0xae60ac8e69414c2dc362d0e6a03af643d1d85b92.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 18_281_130 - 1);
        vm.label(address(USDC_T), "USDC");
        vm.label(address(ROUTER), "DePayRouterV1");
        vm.label(UNI_PLUGIN, "DePayRouterV1Uniswap01");
    }

    function _applyPatch() internal {
        vm.etch(address(ROUTER), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched router is drained of its idle USDC (same exploit contract,
    /// same calls, same fork block as the Playground run).
    function test_vulnerable_routerUsdcDrained() public {
        uint256 routerBefore = USDC_T.balanceOf(address(ROUTER));
        DePayRouterDrain drain = new DePayRouterDrain();
        drain.run();
        uint256 profit = USDC_T.balanceOf(address(drain));
        emit log_named_decimal_uint("vulnerable: router USDC before", routerBefore, 6);
        emit log_named_decimal_uint("vulnerable: router USDC after", USDC_T.balanceOf(address(ROUTER)), 6);
        emit log_named_decimal_uint("vulnerable: attacker profit", profit, 6);
        assertEq(routerBefore, 877_961_918, "router's idle USDC at the fork block");
        assertEq(USDC_T.balanceOf(address(ROUTER)), 0, "router drained");
        assertEq(profit, 870_917_088, "attacker keeps the drained USDC minus the flash fee");
    }

    /// The patched router: the same attack reverts at the input-token post-condition and the
    /// router keeps every unit of its USDC.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 routerBefore = USDC_T.balanceOf(address(ROUTER));
        DePayRouterDrain drain = new DePayRouterDrain();
        vm.expectRevert(bytes("DePay: Insufficient balance after payment!"));
        drain.run();
        emit log_named_decimal_uint("patched: router USDC before", routerBefore, 6);
        emit log_named_decimal_uint("patched: router USDC after", USDC_T.balanceOf(address(ROUTER)), 6);
        emit log_named_decimal_uint("patched: attacker USDC", USDC_T.balanceOf(address(drain)), 6);
        assertEq(USDC_T.balanceOf(address(ROUTER)), routerBefore, "router keeps its idle USDC");
        assertEq(USDC_T.balanceOf(address(drain)), 0, "attacker gains nothing");
    }

    /// An honest token swap through the patched router still works: the payer's USDC is
    /// swapped to WETH by the approved Uniswap plugin, the router's pre-existing USDC is untouched.
    function test_patched_tokenSwapStillWorks() public {
        _applyPatch();
        address payer = makeAddr("payer");
        uint256 amountIn = 1_000e6;
        deal(address(USDC_T), payer, amountIn);

        address[] memory path = new address[](2);
        (path[0], path[1]) = (address(USDC_T), address(WETH_T));
        uint256 expectedOut = UNI_ROUTER.getAmountsOut(amountIn, path)[1];
        uint256[] memory amounts = new uint256[](3);
        (amounts[0], amounts[1], amounts[2]) = (amountIn, expectedOut, block.timestamp + 1 hours);
        address[] memory plugins = new address[](1);
        plugins[0] = UNI_PLUGIN;

        uint256 routerUsdcBefore = USDC_T.balanceOf(address(ROUTER));
        uint256 routerWethBefore = WETH_T.balanceOf(address(ROUTER));
        vm.startPrank(payer);
        USDC_T.approve(address(ROUTER), amountIn);
        assertTrue(ROUTER.route(path, amounts, new address[](0), plugins, new string[](0)));
        vm.stopPrank();

        emit log_named_decimal_uint("patched: WETH received by the router", WETH_T.balanceOf(address(ROUTER)) - routerWethBefore, 18);
        assertEq(USDC_T.balanceOf(payer), 0, "payer paid amountIn");
        assertEq(USDC_T.balanceOf(address(ROUTER)), routerUsdcBefore, "router's own USDC untouched");
        assertEq(WETH_T.balanceOf(address(ROUTER)) - routerWethBefore, expectedOut, "swap output arrived");
    }

    /// ETH as the input token: the snapshot deducts msg.value (as _balanceBefore always did),
    /// so an honest ETH -> USDC swap passes the new input check.
    function test_patched_ethSwapStillWorks() public {
        _applyPatch();
        address payer = makeAddr("payer");
        uint256 amountIn = 1 ether;
        vm.deal(payer, amountIn);

        address[] memory uniPath = new address[](2);
        (uniPath[0], uniPath[1]) = (address(WETH_T), address(USDC_T));
        uint256 expectedOut = UNI_ROUTER.getAmountsOut(amountIn, uniPath)[1];
        address[] memory path = new address[](2);
        (path[0], path[1]) = (ETH, address(USDC_T));
        uint256[] memory amounts = new uint256[](3);
        (amounts[0], amounts[1], amounts[2]) = (amountIn, expectedOut, block.timestamp + 1 hours);
        address[] memory plugins = new address[](1);
        plugins[0] = UNI_PLUGIN;

        uint256 routerEthBefore = address(ROUTER).balance;
        uint256 routerUsdcBefore = USDC_T.balanceOf(address(ROUTER));
        vm.prank(payer);
        assertTrue(ROUTER.route{value: amountIn}(path, amounts, new address[](0), plugins, new string[](0)));

        emit log_named_decimal_uint("patched: USDC received by the router", USDC_T.balanceOf(address(ROUTER)) - routerUsdcBefore, 6);
        assertEq(address(ROUTER).balance, routerEthBefore, "the paid-in ETH was spent on the swap");
        assertEq(USDC_T.balanceOf(address(ROUTER)) - routerUsdcBefore, expectedOut, "swap output arrived");
    }
}
