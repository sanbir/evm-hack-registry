// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {FractalProtocolExploit} from "./FractalProtocol_exp.sol";

// Patch verification for the Fractal Protocol (May 2026) stale-price drain.
//
// The fix (patch/fix.diff): after its own _compute(), Vault.deposit() requires
// currentPeriod to equal today's day. _compute() advances at most 30 days per call, so on
// a vault that is further behind the deposit reverts instead of minting USDF at a price
// that the attacker can then raise with compute() and redeem. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/Vault.sol) compiled with the
// on-chain implementation's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
// It is etched over the Vault implementation behind the proxy 0x80e1...2a09.
//
// Run offline: _shared/run_poc.sh 2026-05-FractalProtocol_exp --match-path test/FractalProtocol_patch.sol -vv

interface IFractalVaultView {
    function currentPeriod() external view returns (uint256);
    function getPeriodOfCurrentEpoch() external view returns (uint256);
    function getTokenPrice() external view returns (uint256);
    function getTotalDeposited() external view returns (uint256);
    function minDepositAmount() external view returns (uint256);
    function compute() external;
    function deposit(uint256 amount) external;
    function withdraw(uint256 amount) external;
}

contract FractalProtocolPatchTest is Test {
    address internal constant ATTACKER = 0xE2AceC13c6d1AAcA584F827a22F2e4A02131e39a;
    address internal constant VAULT_PROXY = 0x80e1a981285181686a3951B05dEd454734892a09;
    address internal constant VAULT_IMPL = 0x038C8535269E4AdC083Ba90388f15788174d7da7;
    address internal constant USDF_ADDR = 0xae48b7C8e096896E32D53F10d0Bf89f82ec7b987;
    IERC20 internal constant USDC_E = IERC20(0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8);
    IERC20 internal constant USDF = IERC20(USDF_ADDR);
    IFractalVaultView internal constant VAULT = IFractalVaultView(VAULT_PROXY);

    string internal constant PATCHED_RUNTIME = "patch/runtime/0x038c8535269e4adc083ba90388f15788174d7da7.hex";

    FractalProtocolExploit internal exploit;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8547", 25149282);
        // The fork state already has code at this test contract's first CREATE address (the
        // original test fails setUp with CreateCollision), so deploy the exploit with CREATE2.
        exploit = new FractalProtocolExploit{salt: bytes32(uint256(0xF4AC7A1))}(ATTACKER);
        vm.label(VAULT_PROXY, "Fractal Vault");
        vm.label(VAULT_IMPL, "Fractal Vault impl");
        vm.label(USDF_ADDR, "USDF");
        vm.label(address(USDC_E), "USDC.e");
    }

    function _applyPatch() internal {
        vm.etch(VAULT_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attack() internal {
        vm.prank(ATTACKER, ATTACKER);
        exploit.attack(VAULT_PROXY, USDF_ADDR);
    }

    /// Control: on the original code the attack drains the vault's USDC.e buffer.
    function test_vulnerable_exploitDrainsVault() public {
        uint256 vaultBefore = USDC_E.balanceOf(VAULT_PROXY);
        uint256 attackerBefore = USDC_E.balanceOf(ATTACKER);
        _attack();
        uint256 profit = USDC_E.balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: vault USDC.e before", vaultBefore, 6);
        emit log_named_decimal_uint("vulnerable: vault USDC.e after", USDC_E.balanceOf(VAULT_PROXY), 6);
        emit log_named_decimal_uint("vulnerable: attacker profit USDC.e", profit, 6);
        assertEq(profit, 13_707_715_574, "attacker profit");
        assertLe(USDC_E.balanceOf(VAULT_PROXY), 1, "vault buffer drained");
    }

    /// The same attack against the patched Vault: the deposit reverts, nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 vaultBefore = USDC_E.balanceOf(VAULT_PROXY);
        uint256 attackerBefore = USDC_E.balanceOf(ATTACKER);
        uint256 periodBefore = VAULT.currentPeriod();
        uint256 depositedBefore = VAULT.getTotalDeposited();
        emit log_named_uint("patched: stored period", periodBefore);
        emit log_named_uint("patched: today's period", VAULT.getPeriodOfCurrentEpoch());

        vm.expectRevert(bytes("Token price not up to date"));
        _attack();

        emit log_named_decimal_uint("patched: vault USDC.e after", USDC_E.balanceOf(VAULT_PROXY), 6);
        assertEq(USDC_E.balanceOf(VAULT_PROXY), vaultBefore, "vault keeps its USDC.e");
        assertEq(USDC_E.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(USDF.balanceOf(address(exploit)), 0, "no USDF minted");
        assertEq(VAULT.currentPeriod(), periodBefore, "state rolled back");
        assertEq(VAULT.getTotalDeposited(), depositedBefore, "book unchanged");
    }

    /// Honest flow on the patched Vault: once compute() has caught the price up, deposits
    /// work, and a deposit followed by a withdrawal in the same block returns no more than
    /// was put in (same price on both sides).
    function test_patched_depositAfterCatchUpAtCurrentPrice() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 1_000e6; // 1,000 USDC.e
        assertGe(amount, VAULT.minDepositAmount(), "above min deposit");
        deal(address(USDC_E), alice, amount);

        vm.startPrank(alice);
        USDC_E.approve(VAULT_PROXY, amount);

        // 78 days behind: the deposit refuses to price at the stale rate.
        vm.expectRevert(bytes("Token price not up to date"));
        VAULT.deposit(amount);

        // Anyone can catch the price up; the 30-day-per-call gas bound is unchanged.
        while (VAULT.currentPeriod() < VAULT.getPeriodOfCurrentEpoch()) VAULT.compute();
        uint256 price = VAULT.getTokenPrice();
        emit log_named_uint("patched: caught-up period", VAULT.currentPeriod());
        emit log_named_decimal_uint("patched: caught-up price", price, 6);

        VAULT.deposit(amount);
        uint256 minted = USDF.balanceOf(alice);
        assertEq(minted, amount * 1e6 / price, "minted at the current price");
        assertEq(USDC_E.balanceOf(alice), 0);

        VAULT.compute(); // no-op: nothing left to accrue in this block
        assertEq(VAULT.getTokenPrice(), price, "price cannot be raised after the deposit");

        VAULT.withdraw(minted);
        vm.stopPrank();
        uint256 back = USDC_E.balanceOf(alice);
        emit log_named_decimal_uint("patched: minted USDF", minted, 6);
        emit log_named_decimal_uint("patched: USDC.e back after same-block withdraw", back, 6);
        assertEq(USDF.balanceOf(alice), 0, "USDF burned");
        assertGt(back, amount * 99 / 100, "withdrawal works");
        assertLe(back, amount, "no same-block profit");
    }
}
