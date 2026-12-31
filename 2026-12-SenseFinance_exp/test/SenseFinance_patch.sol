// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {
    Exploit,
    IERC20,
    WETH,
    STETH,
    WSTETH,
    FEED,
    PERIPHERY,
    DIVIDER,
    ADAPTER,
    MATURITY
} from "./2026-12-SenseFinance.sol";

// Patch verification for the Sense Finance wstETH adapter drain (Ethereum, 2026-12-28).
//
// The fix (patch/fix.diff): WstETHAdapter.scale() returns Lido's own wstETH rate,
// getPooledEthByShares(1 ether), instead of that rate multiplied by safe_price_value(), the
// stETH/ETH price that anyone can store in Lido's price feed from the Curve pool's spot get_dy.
// The adapter is the contract whose code is etched. patch/runtime/<address>.hex is the patched
// source compiled with the on-chain adapter's exact settings (the original source reproduces the
// deployed bytecode, so the patched runtime differs only by the fix) with the adapter's immutables
// carried over; crypto-training's scripts/build-poc-patch.mjs builds it, and it is the same code
// the EVM Playground runs in "Patched" mode. vm.etch replaces only the code, so the adapter's
// storage and its wstETH balance are preserved.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-SenseFinance_exp -vv

interface IAdapter {
    function scale() external returns (uint256);
    function ifee() external view returns (uint256);
}

interface ILido {
    function getPooledEthByShares(uint256) external view returns (uint256);
}

address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee

contract SenseFinance_patch is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x36c744dd2916e9e04173bee9d93d554f955a999d.hex";

    uint256 constant PROFIT_WSTETH = 0x06ab1e5c00ee2e1c; // 0.480511165746523676, the on-chain transfer
    uint256 constant PROFIT_WETH = 0x0027f07bc856f22f; // 0.011241938524500527, the on-chain transfer
    uint256 constant ADAPTER_LOSS = 689_178_534_350_070_845; // 0.689178534350070845 wstETH

    uint256 constant SPONSOR_STAKE = 0.25 ether; // WETH stake the Periphery pulls from a sponsor
    uint256 constant LOW_PRICE = 0.9583 ether; // the stETH/ETH price the attack stores (rounded)

    function setUp() public {
        // Same fork point as the PoC: the attack is transaction 0 of block 26,731,346.
        vm.createSelectFork("http://127.0.0.1:8545", 26_731_345);
        vm.roll(26_731_346);
        vm.warp(0x6b32cd03);
        vm.label(ADAPTER, "Sense wstETH adapter");
        vm.label(address(FEED), "Lido stETH safe price feed");
        vm.label(address(DIVIDER), "Sense Divider");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(ADAPTER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _newExploit() internal returns (Exploit) {
        // Salted like the PoC: the test contract's default CREATE address holds ETH on mainnet.
        return new Exploit{salt: keccak256("SenseFinance")}();
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-SenseFinance.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original adapter the exploit takes 0.6892 wstETH out of the adapter.
    function test_vulnerable_adapterDrained() public {
        uint256 wstBefore = WSTETH.balanceOf(ATTACKER);
        uint256 wethBefore = WETH.balanceOf(ATTACKER);
        uint256 adapterBefore = WSTETH.balanceOf(ADAPTER);

        _newExploit().run();

        uint256 wstGain = WSTETH.balanceOf(ATTACKER) - wstBefore;
        uint256 wethGain = WETH.balanceOf(ATTACKER) - wethBefore;
        uint256 adapterLoss = adapterBefore - WSTETH.balanceOf(ADAPTER);
        emit log_named_decimal_uint("vulnerable: attacker wstETH gain", wstGain, 18);
        emit log_named_decimal_uint("vulnerable: attacker WETH gain", wethGain, 18);
        emit log_named_decimal_uint("vulnerable: adapter wstETH loss", adapterLoss, 18);
        emit log_named_decimal_uint("vulnerable: stored stETH/ETH price left behind", FEED.safe_price_value(), 18);
        assertEq(wstGain, PROFIT_WSTETH, "wstETH gain equals the on-chain transfer");
        assertEq(wethGain, PROFIT_WETH, "WETH gain equals the on-chain transfer");
        assertEq(adapterLoss, ADAPTER_LOSS, "adapter loses 0.6892 wstETH");
    }

    /// Patched adapter: the same exploit reverts and the adapter keeps its wstETH.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 wstBefore = WSTETH.balanceOf(ATTACKER);
        uint256 wethBefore = WETH.balanceOf(ATTACKER);
        uint256 adapterBefore = WSTETH.balanceOf(ADAPTER);
        uint256 priceBefore = FEED.safe_price_value();

        Exploit exploit = _newExploit();
        // issue() and combine() now see the same scale, so combine() returns only what was issued
        // (less the issuance fee). The exploit ends 0.2519 wstETH short of its SparkLend flash
        // loan, and wstETH's transferFrom for the repayment reverts.
        vm.expectRevert(bytes("ERC20: transfer amount exceeds balance"));
        exploit.run();

        emit log_named_decimal_uint("patched: attacker wstETH gain", WSTETH.balanceOf(ATTACKER) - wstBefore, 18);
        emit log_named_decimal_uint("patched: adapter wstETH loss", adapterBefore - WSTETH.balanceOf(ADAPTER), 18);
        assertEq(WSTETH.balanceOf(ATTACKER), wstBefore, "attacker gains no wstETH");
        assertEq(WETH.balanceOf(ATTACKER), wethBefore, "attacker gains no WETH");
        assertEq(WSTETH.balanceOf(ADAPTER), adapterBefore, "adapter keeps its wstETH");
        assertEq(FEED.safe_price_value(), priceBefore, "stored price is back where it was");
    }

    // ------------------------------------------------------------------
    // The attack's core without the flash loan: sponsor at a low stored price, issue at the
    // normal one, combine at a low one. The feed's stored value is set with vm.mockCall, which is
    // all the adapter ever sees of it.
    // ------------------------------------------------------------------

    function _storedPrice(uint256 price) internal {
        vm.mockCall(address(FEED), abi.encodeWithSelector(FEED.safe_price_value.selector), abi.encode(price));
    }

    function _issueThenCombineAcrossPriceDrop(uint256 tBal) internal returns (uint256 out) {
        deal(address(WETH), address(this), SPONSOR_STAKE);
        deal(address(WSTETH), address(this), tBal);
        WETH.approve(address(PERIPHERY), SPONSOR_STAKE);
        WSTETH.approve(address(DIVIDER), tBal);

        _storedPrice(LOW_PRICE);
        PERIPHERY.sponsorSeries(ADAPTER, MATURITY, false);
        vm.clearMockedCalls();
        uint256 pt = DIVIDER.issue(ADAPTER, MATURITY, tBal); // normal stored price
        _storedPrice(LOW_PRICE);
        out = DIVIDER.combine(ADAPTER, MATURITY, pt);
        vm.clearMockedCalls();
    }

    /// Control: on the original adapter a drop in the stored price between issue() and combine()
    /// pays out more wstETH than went in.
    function test_vulnerable_priceDropInflatesCombine() public {
        uint256 adapterBefore = WSTETH.balanceOf(ADAPTER);
        uint256 out = _issueThenCombineAcrossPriceDrop(10 ether);
        emit log_named_decimal_uint("vulnerable: wstETH out for 10 wstETH in", out, 18);
        assertGt(out, 10 ether, "combine returns more than was issued");
        assertLt(WSTETH.balanceOf(ADAPTER), adapterBefore, "the adapter pays the difference");
    }

    /// Patched adapter: the stored price no longer moves the scale, so the same sequence returns
    /// the deposit less the issuance fee and the adapter loses nothing.
    function test_patched_priceDropDoesNotInflateCombine() public {
        _applyPatch();
        uint256 adapterBefore = WSTETH.balanceOf(ADAPTER);
        uint256 fee = (10 ether * IAdapter(ADAPTER).ifee()) / 1e18;
        uint256 out = _issueThenCombineAcrossPriceDrop(10 ether);
        emit log_named_decimal_uint("patched: wstETH out for 10 wstETH in", out, 18);
        emit log_named_decimal_uint("patched: issuance fee kept by the adapter", fee, 18);
        assertLe(out, 10 ether - fee, "combine never returns more than was issued");
        assertApproxEqAbs(out, 10 ether - fee, 2, "combine returns the deposit less the fee");
        assertGe(WSTETH.balanceOf(ADAPTER), adapterBefore + fee, "the adapter keeps the fee and loses nothing");
    }

    // ------------------------------------------------------------------
    // Honest use of the patched adapter
    // ------------------------------------------------------------------

    /// scale() is Lido's wstETH rate, and an honest sponsor / issue / combine round trip returns
    /// the deposit less the issuance fee.
    function test_patched_issueCombineRoundTrip() public {
        _applyPatch();
        uint256 lidoRate = ILido(address(STETH)).getPooledEthByShares(1 ether);
        uint256 scale = IAdapter(ADAPTER).scale();
        emit log_named_decimal_uint("patched: scale()", scale, 18);
        assertEq(scale, lidoRate, "scale is Lido's stETH per wstETH");
        assertGt(scale, 1 ether, "scale is a sane wstETH rate");

        uint256 tBal = 5 ether;
        deal(address(WETH), address(this), SPONSOR_STAKE);
        deal(address(WSTETH), address(this), tBal);
        WETH.approve(address(PERIPHERY), SPONSOR_STAKE);
        WSTETH.approve(address(DIVIDER), tBal);
        uint256 adapterBefore = WSTETH.balanceOf(ADAPTER);
        uint256 fee = (tBal * IAdapter(ADAPTER).ifee()) / 1e18;

        (address pt, address yt) = PERIPHERY.sponsorSeries(ADAPTER, MATURITY, false);
        uint256 uBal = DIVIDER.issue(ADAPTER, MATURITY, tBal);
        assertEq(uBal, ((tBal - fee) * scale) / 1e18, "PT/YT minted at Lido's rate");
        assertEq(IERC20(pt).balanceOf(address(this)), uBal, "PT minted");
        assertEq(IERC20(yt).balanceOf(address(this)), uBal, "YT minted");
        assertEq(WSTETH.balanceOf(ADAPTER), adapterBefore + tBal, "adapter holds the deposit");

        uint256 out = DIVIDER.combine(ADAPTER, MATURITY, uBal);
        emit log_named_decimal_uint("patched: wstETH back for 5 wstETH in", out, 18);
        assertEq(WSTETH.balanceOf(address(this)), out, "wstETH returned to the user");
        assertApproxEqAbs(out, tBal - fee, 2, "round trip returns the deposit less the fee");
        assertEq(IERC20(pt).balanceOf(address(this)), 0, "PT burned");
        assertEq(IERC20(yt).balanceOf(address(this)), 0, "YT burned");
    }
}
