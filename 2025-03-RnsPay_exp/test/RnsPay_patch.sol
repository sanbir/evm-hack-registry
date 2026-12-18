// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

// The PoC's own attack contract (RnsPayExploit, FakeToken), IRnsPay and constants, reused unchanged.
import "./RnsPay_exp.sol";

// Patch verification for RnsPay (Ethereum, March 2025).
//
// The fix (patch/fix.diff): _convert() starts with
// `if(!exchanges[payment.dexRouterContractAddress]) revert ExchangeNotApproved();`, the check of
// DePay Router V2 that RnsPay was forked from. The patched runtime in patch/runtime/<address>.hex
// is the patched source (patch/src/Rnspay.sol) compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-03-RnsPay_exp --match-path test/RnsPay_patch.sol -vv

interface IRnsPayAdmin {
    function owner() external view returns (address);
    function exchanges(address exchange) external view returns (bool);
    function enable(address exchange, bool enabled) external returns (bool);
}

contract RnsPayPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x4c7f92d77b331ea74092e2e347c9fd026faa1c3f.hex";
    // The fork state already holds code at this test contract's first CREATE address (the
    // original PoC's exploit), so the exploit is deployed with CREATE2 instead.
    bytes32 constant SALT = keccak256("RnsPay_patch");
    bytes4 constant EXCHANGE_NOT_APPROVED = bytes4(keccak256("ExchangeNotApproved()"));
    // RnsPay.owner() at block 21,988,705 (eth_call on mainnet). The sparse fork snapshot never
    // read Ownable's slot 0, so the functionality test writes the real value back.
    address constant RNS_PAY_OWNER = 0xb997b0A6eea9b3ABd05b3Be143892FFa05FF29B8;

    IERC20 constant usdc = IERC20(USDC_TOKEN);
    IERC20 constant weth = IERC20(WETH_TOKEN);
    IRnsPayAdmin constant rnsPay = IRnsPayAdmin(RNS_PAY);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 21_988_705);
        vm.label(RNS_PAY, "RnsPay");
        vm.label(USDC_TOKEN, "USDC");
        vm.label(WETH_TOKEN, "WETH");
        vm.label(UNISWAP_V2_ROUTER, "Uniswap V2 Router");
        vm.label(USDC_ALLOWANCE_VICTIM, "USDC allowance victim");
    }

    function _applyPatch() internal {
        vm.etch(RNS_PAY, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched RnsPay pulls 1,050 USDC from the victim and the attacker cashes out.
    function test_vulnerable_drainsApprovedUsdc() public {
        uint256 victimBefore = usdc.balanceOf(USDC_ALLOWANCE_VICTIM);
        uint256 attackerBefore = ATTACKER.balance;

        RnsPayExploit exploit = new RnsPayExploit{salt: SALT}();
        exploit.attack();

        uint256 stolen = victimBefore - usdc.balanceOf(USDC_ALLOWANCE_VICTIM);
        uint256 profit = ATTACKER.balance - attackerBefore;
        emit log_named_decimal_uint("vulnerable: victim USDC lost", stolen, 6);
        emit log_named_decimal_uint("vulnerable: attacker ETH profit", profit, 18);
        assertEq(stolen, STOLEN_USDC_AMOUNT, "victim drained through RnsPay's allowance");
        assertGt(profit, 0.46 ether, "attacker cashes out");
    }

    /// The patched RnsPay: the same attack reverts in _convert() and the victim keeps everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        assertFalse(rnsPay.exchanges(USDC_TOKEN), "USDC was never an approved exchange");
        uint256 victimBefore = usdc.balanceOf(USDC_ALLOWANCE_VICTIM);
        uint256 allowanceBefore = usdc.allowance(USDC_ALLOWANCE_VICTIM, RNS_PAY);
        uint256 attackerBefore = ATTACKER.balance;

        RnsPayExploit exploit = new RnsPayExploit{salt: SALT}();
        vm.expectRevert(EXCHANGE_NOT_APPROVED);
        exploit.attack();

        emit log_named_decimal_uint("patched: victim USDC kept", usdc.balanceOf(USDC_ALLOWANCE_VICTIM), 6);
        emit log_named_decimal_uint("patched: victim allowance to RnsPay", usdc.allowance(USDC_ALLOWANCE_VICTIM, RNS_PAY), 6);
        assertEq(usdc.balanceOf(USDC_ALLOWANCE_VICTIM), victimBefore, "victim keeps its USDC");
        assertEq(usdc.allowance(USDC_ALLOWANCE_VICTIM, RNS_PAY), allowanceBefore, "allowance untouched");
        assertEq(usdc.balanceOf(address(exploit)), 0, "exploit received no USDC");
        assertEq(ATTACKER.balance, attackerBefore, "attacker gains nothing");
    }

    /// The patched RnsPay still converts a payment through an exchange the owner approved:
    /// alice pays 1,000 USDC, RnsPay swaps it on Uniswap V2 and pays the merchant and the fee in WETH.
    function test_patched_paymentThroughApprovedExchange() public {
        _applyPatch();
        vm.store(RNS_PAY, bytes32(uint256(0)), bytes32(uint256(uint160(RNS_PAY_OWNER))));
        assertEq(rnsPay.owner(), RNS_PAY_OWNER);
        vm.prank(RNS_PAY_OWNER);
        rnsPay.enable(UNISWAP_V2_ROUTER, true);
        assertTrue(rnsPay.exchanges(UNISWAP_V2_ROUTER));

        address alice = makeAddr("alice");
        address merchant = makeAddr("merchant");
        address feeReceiver = makeAddr("feeReceiver");
        uint256 amountIn = 1_000e6;
        vm.prank(USDC_ALLOWANCE_VICTIM); // fund alice with real USDC from the fork state
        usdc.transfer(alice, amountIn);

        address[] memory path = new address[](2);
        path[0] = USDC_TOKEN;
        path[1] = WETH_TOKEN;
        uint256 out = IUniswapV2Router(payable(UNISWAP_V2_ROUTER)).getAmountsOut(amountIn, path)[1];
        uint256 fee = out / 100;

        IRnsPay.Payment memory payment = IRnsPay.Payment({
            orderId: "order-1",
            payTokenAmountIn: amountIn,
            receiptTokenAmountOut: out - fee,
            feeAmount: fee,
            payTokenContractAddress: USDC_TOKEN,
            dexRouterContractAddress: UNISWAP_V2_ROUTER,
            receiptTokenContractAddress: WETH_TOKEN,
            receiverWalletAddress: merchant,
            feeReceiverAddress: feeReceiver,
            exchangeType: 1, // pull: RnsPay approves the router for amountIn
            dexRouterFeedData: abi.encodeWithSelector(
                IUniswapV2Router.swapExactTokensForTokens.selector, amountIn, out, path, RNS_PAY, block.timestamp
            ),
            orderInvalidatedMoment: block.timestamp
        });

        uint256 rnsUsdcBefore = usdc.balanceOf(RNS_PAY);
        vm.startPrank(alice);
        usdc.approve(RNS_PAY, amountIn);
        assertTrue(IRnsPay(RNS_PAY).pay(payment));
        vm.stopPrank();

        emit log_named_decimal_uint("patched: merchant WETH received", weth.balanceOf(merchant), 18);
        emit log_named_decimal_uint("patched: fee receiver WETH", weth.balanceOf(feeReceiver), 18);
        assertEq(usdc.balanceOf(alice), 0, "alice paid 1,000 USDC");
        assertEq(weth.balanceOf(merchant), out - fee, "merchant paid in WETH");
        assertEq(weth.balanceOf(feeReceiver), fee, "fee paid");
        assertEq(usdc.balanceOf(RNS_PAY), rnsUsdcBefore, "RnsPay keeps no USDC");
        assertEq(usdc.allowance(RNS_PAY, UNISWAP_V2_ROUTER), 0, "router approval reset");

        // Disabling the exchange closes it again.
        vm.prank(RNS_PAY_OWNER);
        rnsPay.enable(UNISWAP_V2_ROUTER, false);
        vm.startPrank(USDC_ALLOWANCE_VICTIM);
        usdc.approve(RNS_PAY, amountIn);
        payment.orderId = "order-2";
        vm.expectRevert(EXCHANGE_NOT_APPROVED);
        IRnsPay(RNS_PAY).pay(payment);
        vm.stopPrank();
    }
}
