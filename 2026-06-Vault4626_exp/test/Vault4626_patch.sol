// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "../interface.sol";
import {
    Vault4626Exploit,
    IVault4626,
    ATTACKER,
    VAULT_PROXY,
    VAULT_IMPLEMENTATION,
    USDC_TOKEN,
    WETH_TOKEN,
    FORK_BLOCK,
    USDC_FLASH_AMOUNT,
    WETH_FLASH_AMOUNT
} from "./Vault4626_exp.sol";

// Patch test for the Vault4626 donation exploit (Base, June 2026).
//
// The vault proxy 0x72dbAA8A... delegatecalls the implementation 0xD0857910...
// Its redeem() falls back to paying ALL available USDC when convertToAssets() (inflated by a
// WETH donation that totalAssets() quotes into USDC) exceeds the idle USDC, and then also
// transfers the LP-origin WETH plus a pro-rata share of the donated WETH on top.
// patch/build-runtime.py recompiles the verified implementation with the protocol's
// "layer B" no-overpayment cap (patch/src/src/Vault4626.sol) and writes the runtime this
// test etches over the implementation address.

interface IUniV3PoolTwap {
    function observe(uint32[] calldata secondsAgos)
        external
        view
        returns (int56[] memory tickCumulatives, uint160[] memory secondsPerLiquidityCumulativeX128s);
}

interface IVaultMathLib {
    function getQuoteAtTick(int24 tick, uint256 baseAmount, address baseToken, address quoteToken)
        external
        pure
        returns (uint256);
}

interface IVault4626Views {
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function twapWindowSeconds() external view returns (uint32);
    function admin() external view returns (address);
    function roleHub() external view returns (address);
    function paused() external view returns (bool);
    function pause() external;
}

address constant WETH_USDC_POOL = 0x6c561B446416E1A00E8E93E221854d6eA4171372; // the vault's pool
address constant VAULT_MATH_LIB = 0x36734b8ed073AC041D82cD1c87E0ec7CE07F22DF; // linked library

contract Vault4626PatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xd08579102fc28355c5839019b730ce58f84e6a4d.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", FORK_BLOCK);
    }

    function _applyPatch() internal {
        vm.etch(VAULT_IMPLEMENTATION, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // WETH -> USDC at the vault's own pricing tick (30-minute TWAP of its pool).
    function _wethInUsdc(uint256 wethAmount) internal view returns (uint256) {
        uint32 window = IVault4626Views(VAULT_PROXY).twapWindowSeconds();
        uint32[] memory secs = new uint32[](2);
        secs[0] = window;
        (int56[] memory cum,) = IUniV3PoolTwap(WETH_USDC_POOL).observe(secs);
        int56 delta = cum[1] - cum[0];
        int24 tick = int24(delta / int56(uint56(window)));
        if (delta < 0 && (delta % int56(uint56(window)) != 0)) tick--;
        return IVaultMathLib(VAULT_MATH_LIB).getQuoteAtTick(tick, wethAmount, WETH_TOKEN, USDC_TOKEN);
    }

    function _vaultBalances() internal view returns (uint256 usdc, uint256 weth, uint256 tvl) {
        usdc = IERC20(USDC_TOKEN).balanceOf(VAULT_PROXY);
        weth = IERC20(WETH_TOKEN).balanceOf(VAULT_PROXY);
        tvl = IVault4626(VAULT_PROXY).totalAssets();
    }

    // The flash-loan-free core of the attack: deposit USDC, donate WETH, redeem every share.
    // Returns what came back.
    function _depositDonateRedeem(uint256 usdcIn, uint256 wethDonation)
        internal
        returns (uint256 usdcOut, uint256 wethOut)
    {
        deal(USDC_TOKEN, address(this), usdcIn);
        deal(WETH_TOKEN, address(this), wethDonation);
        IERC20(USDC_TOKEN).approve(VAULT_PROXY, usdcIn);
        uint256 shares = IVault4626(VAULT_PROXY).deposit(usdcIn, address(this));
        if (wethDonation > 0) IERC20(WETH_TOKEN).transfer(VAULT_PROXY, wethDonation);
        IVault4626(VAULT_PROXY).redeem(shares, address(this), address(this));
        usdcOut = IERC20(USDC_TOKEN).balanceOf(address(this));
        wethOut = IERC20(WETH_TOKEN).balanceOf(address(this));
    }

    // Control: the original implementation pays the attacker ~13.53 WETH and the vault loses value.
    // (18.366634484619156667 - 4.837426434749649311 = 13.529208049869507356 WETH, as in output.txt.)
    function test_vulnerable_donationRedeemDrainsVault() public {
        (,, uint256 tvl0) = _vaultBalances();
        uint256 before = IERC20(WETH_TOKEN).balanceOf(ATTACKER);
        Vault4626Exploit exploit = new Vault4626Exploit();
        vm.prank(ATTACKER);
        exploit.start();
        uint256 profit = IERC20(WETH_TOKEN).balanceOf(ATTACKER) - before;
        (,, uint256 tvl1) = _vaultBalances();
        emit log_named_decimal_uint("attacker WETH profit", profit, 18);
        emit log_named_decimal_uint("vault totalAssets before (USDC)", tvl0, 6);
        emit log_named_decimal_uint("vault totalAssets after (USDC)", tvl1, 6);
        assertEq(profit, 13_529_208_049_869_507_356, "profit reproduced");
        assertLt(tvl1, tvl0, "vault drained");
    }

    // Same attack contract, same calls, same block, patched implementation: redeem now pays at most
    // the fair pro-rata share, so the attacker cannot repay the 12.92 WETH Balancer loan and the
    // whole transaction reverts. The vault keeps every token and the attacker gains nothing.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 usdc0, uint256 weth0, uint256 tvl0) = _vaultBalances();
        uint256 supply0 = IVault4626Views(VAULT_PROXY).totalSupply();
        uint256 before = IERC20(WETH_TOKEN).balanceOf(ATTACKER);
        Vault4626Exploit exploit = new Vault4626Exploit();
        vm.prank(ATTACKER);
        vm.expectRevert();
        exploit.start();
        (uint256 usdc1, uint256 weth1, uint256 tvl1) = _vaultBalances();
        assertEq(IERC20(WETH_TOKEN).balanceOf(ATTACKER), before, "no WETH profit");
        assertEq(usdc1, usdc0, "vault USDC intact");
        assertEq(weth1, weth0, "vault WETH intact");
        assertEq(tvl1, tvl0, "vault totalAssets intact");
        assertEq(IVault4626Views(VAULT_PROXY).totalSupply(), supply0, "share supply intact");
        emit log_named_decimal_uint("vault totalAssets (USDC), unchanged", tvl1, 6);
    }

    // The same deposit -> donate -> redeem sequence with the attacker's own money (no flash loans,
    // so nothing reverts): on the original code it returns more value than it put in...
    function test_vulnerable_selfFundedDonationGains() public {
        uint256 valueIn = USDC_FLASH_AMOUNT + _wethInUsdc(WETH_FLASH_AMOUNT);
        (uint256 usdcOut, uint256 wethOut) = _depositDonateRedeem(USDC_FLASH_AMOUNT, WETH_FLASH_AMOUNT);
        uint256 valueOut = usdcOut + _wethInUsdc(wethOut);
        emit log_named_decimal_uint("USDC out", usdcOut, 6);
        emit log_named_decimal_uint("WETH out", wethOut, 18);
        emit log_named_decimal_uint("gain (USDC value)", valueOut - valueIn, 6);
        assertGt(valueOut, valueIn + 15_000e6, "original pays > 15k USDC of other holders' value");
    }

    // ...and on the patched code the WETH payout is capped, so the round trip returns no more value
    // than was put in (the donation is shared with the other holders instead).
    function test_patched_selfFundedDonationNoGain() public {
        _applyPatch();
        uint256 valueIn = USDC_FLASH_AMOUNT + _wethInUsdc(WETH_FLASH_AMOUNT);
        (uint256 usdcOut, uint256 wethOut) = _depositDonateRedeem(USDC_FLASH_AMOUNT, WETH_FLASH_AMOUNT);
        uint256 valueOut = usdcOut + _wethInUsdc(wethOut);
        emit log_named_decimal_uint("USDC out", usdcOut, 6);
        emit log_named_decimal_uint("WETH out", wethOut, 18);
        emit log_named_decimal_uint("loss (USDC value)", valueIn - valueOut, 6);
        assertLe(valueOut, valueIn, "no gain from donating");
        assertLt(wethOut, WETH_FLASH_AMOUNT, "cannot even recover the donated WETH");
    }

    // Functionality: an honest large depositor (no donation) deposits and redeems the same amount
    // as the attack. Without the donation convertToAssets() stays below the idle USDC, so redeem pays
    // USDC only, and the patched code pays exactly what the original pays.
    function test_patched_honestRedeemPaysSameAsOriginal() public {
        uint256 amount = 1_000_000e6;
        uint256 snap = vm.snapshotState();
        (uint256 usdcOrig, uint256 wethOrig) = _depositDonateRedeem(amount, 0);
        vm.revertToState(snap);

        _applyPatch();
        (uint256 usdcPatched, uint256 wethPatched) = _depositDonateRedeem(amount, 0);
        emit log_named_decimal_uint("USDC out (patched)", usdcPatched, 6);
        emit log_named_decimal_uint("WETH out (patched)", wethPatched, 18);
        assertEq(usdcPatched, usdcOrig, "same USDC as the original");
        assertEq(wethPatched, wethOrig, "same WETH as the original");
        assertGe(usdcPatched, amount - 1, "honest redeem returns its deposit");
        assertLe(usdcPatched, amount, "and no more");
    }

    // deposit -> admin pause() (unwinds the LP into the vault) -> redeem every share.
    function _depositPauseRedeem(uint256 usdcIn) internal returns (uint256 usdcOut, uint256 wethOut) {
        deal(USDC_TOKEN, address(this), usdcIn);
        IERC20(USDC_TOKEN).approve(VAULT_PROXY, usdcIn);
        uint256 shares = IVault4626(VAULT_PROXY).deposit(usdcIn, address(this));
        require(IVault4626Views(VAULT_PROXY).roleHub() == address(0), "pre-V2 admin model expected");
        vm.prank(IVault4626Views(VAULT_PROXY).admin());
        IVault4626Views(VAULT_PROXY).pause();
        assertTrue(IVault4626Views(VAULT_PROXY).paused(), "paused");
        IVault4626(VAULT_PROXY).redeem(shares, address(this), address(this));
        usdcOut = IERC20(USDC_TOKEN).balanceOf(address(this));
        wethOut = IERC20(WETH_TOKEN).balanceOf(address(this));
    }

    // Functionality through the capped code: after pause() the vault holds USDC and WETH, and redeem
    // pays both pro-rata (the liq == 0 branch). That WETH payout goes through the new cap, which does
    // not bind for a fair pro-rata payout: the patched code pays what the original pays, and the
    // honest depositor gets back the value of the deposit.
    function test_patched_proRataRedeemAfterPauseNotCapped() public {
        uint256 amount = 1_000_000e6;
        uint256 snap = vm.snapshotState();
        (uint256 usdcOrig, uint256 wethOrig) = _depositPauseRedeem(amount);
        vm.revertToState(snap);

        _applyPatch();
        (uint256 usdcPatched, uint256 wethPatched) = _depositPauseRedeem(amount);
        emit log_named_decimal_uint("USDC out (patched)", usdcPatched, 6);
        emit log_named_decimal_uint("WETH out (patched)", wethPatched, 18);
        emit log_named_decimal_uint("WETH out (original)", wethOrig, 18);
        assertGt(wethPatched, 0, "pro-rata WETH paid out");
        assertEq(usdcPatched, usdcOrig, "same USDC as the original");
        assertApproxEqAbs(wethPatched, wethOrig, 1e9, "same WETH as the original (cap rounding only)");
        uint256 valueOut = usdcPatched + _wethInUsdc(wethPatched);
        emit log_named_decimal_uint("value out (USDC)", valueOut, 6);
        assertApproxEqRel(valueOut, amount, 0.005e18, "honest redeem returns ~its deposit");
    }

    // Functionality: a small deposit and redeem still work and return the deposit (minus rounding).
    function test_patched_smallDepositRedeem() public {
        _applyPatch();
        uint256 amount = 1_000e6;
        (uint256 usdcOut, uint256 wethOut) = _depositDonateRedeem(amount, 0);
        emit log_named_decimal_uint("USDC out", usdcOut, 6);
        assertEq(wethOut, 0);
        assertGe(usdcOut, amount * 999 / 1000, "returns the deposit");
        assertLe(usdcOut, amount, "no more than the deposit");
        assertEq(IVault4626Views(VAULT_PROXY).balanceOf(address(this)), 0, "shares burned");
    }
}
