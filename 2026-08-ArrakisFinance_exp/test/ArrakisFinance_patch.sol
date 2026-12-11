// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {
    ArrakisFinanceExploit,
    IArrakisVault,
    ATTACKER,
    VAULT,
    VAULT_IMPL,
    POOL,
    WETH_TOKEN,
    ENS_TOKEN,
    FORK_BLOCK
} from "./ArrakisFinance_exp.sol";

// Patch verification for the Arrakis G-UNI ENS/WETH vault sandwich (Aug 2026).
//
// The fix (patch/fix.diff): ArrakisVaultV1 records the block in which an account receives
// freshly minted shares (or is handed such shares by transfer), and its ERC-20
// _beforeTokenTransfer hook rejects a burn of those shares in the same block. mint() and
// burn() can then no longer be sandwiched around a price move inside one transaction.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings, immutables carried over;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode. It is etched over the implementation the vault
// proxy delegates to.
//
// Run offline: _shared/run_poc.sh 2026-08-ArrakisFinance_exp --match-path test/ArrakisFinance_patch.sol -vv

interface IVaultParams {
    function balanceOf(address) external view returns (uint256);
}

contract ArrakisFinancePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xd68b055fb444d136e3ac4df023f4c42334f06395.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(VAULT, "G-UNI ENS-WETH vault");
        vm.label(VAULT_IMPL, "ArrakisVaultV1");
        vm.label(POOL, "Uni V3 ENS/WETH");
    }

    function _applyPatch() internal {
        vm.etch(VAULT_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attack() internal {
        ArrakisFinanceExploit exploit = new ArrakisFinanceExploit(ATTACKER);
        vm.prank(ATTACKER);
        exploit.attack();
    }

    /// Control: on the original code the sandwich nets ~2.941 WETH out of the vault.
    function test_vulnerable_sandwichDrainsVault() public {
        uint256 vaultWethBefore = IERC20(WETH_TOKEN).balanceOf(VAULT);
        uint256 attackerBefore = IERC20(WETH_TOKEN).balanceOf(ATTACKER);

        _attack();

        uint256 profit = IERC20(WETH_TOKEN).balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: vault WETH before", vaultWethBefore, 18);
        emit log_named_decimal_uint("vulnerable: vault WETH after", IERC20(WETH_TOKEN).balanceOf(VAULT), 18);
        assertGt(profit, 2.9 ether, "vulnerable vault should be sandwiched");
    }

    /// Same attack on the patched code: burn() reverts in the hook, everything unwinds.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 vaultWethBefore = IERC20(WETH_TOKEN).balanceOf(VAULT);
        uint256 vaultEnsBefore = IERC20(ENS_TOKEN).balanceOf(VAULT);
        uint256 supplyBefore = IArrakisVault(VAULT).totalSupply();
        (uint256 u0Before, uint256 u1Before) = IArrakisVault(VAULT).getUnderlyingBalances();
        uint256 attackerBefore = IERC20(WETH_TOKEN).balanceOf(ATTACKER);

        ArrakisFinanceExploit exploit = new ArrakisFinanceExploit(ATTACKER);
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("burn in mint block"));
        exploit.attack();

        (uint256 u0After, uint256 u1After) = IArrakisVault(VAULT).getUnderlyingBalances();
        emit log_named_decimal_uint("patched: vault WETH (idle) after", IERC20(WETH_TOKEN).balanceOf(VAULT), 18);
        emit log_named_decimal_uint("patched: vault ENS (idle) after", IERC20(ENS_TOKEN).balanceOf(VAULT), 18);
        emit log_named_decimal_uint("patched: attacker WETH profit", IERC20(WETH_TOKEN).balanceOf(ATTACKER) - attackerBefore, 18);
        assertEq(IERC20(WETH_TOKEN).balanceOf(VAULT), vaultWethBefore, "vault WETH unchanged");
        assertEq(IERC20(ENS_TOKEN).balanceOf(VAULT), vaultEnsBefore, "vault ENS unchanged");
        assertEq(IArrakisVault(VAULT).totalSupply(), supplyBefore, "no shares minted");
        assertEq(u0After, u0Before, "underlying WETH unchanged");
        assertEq(u1After, u1Before, "underlying ENS unchanged");
        assertEq(IERC20(WETH_TOKEN).balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
    }

    function _honestMint(address user) internal returns (uint256 shares, uint256 in0, uint256 in1) {
        deal(WETH_TOKEN, user, 10 ether);
        deal(ENS_TOKEN, user, 1_000 ether);
        vm.startPrank(user);
        IERC20(WETH_TOKEN).approve(VAULT, type(uint256).max);
        IERC20(ENS_TOKEN).approve(VAULT, type(uint256).max);
        (,, shares) = IArrakisVault(VAULT).getMintAmounts(10 ether, 1_000 ether);
        (in0, in1,) = IArrakisVault(VAULT).mint(shares, user);
        vm.stopPrank();
    }

    /// The patched vault still serves honest LPs: mint at the market price, then burn in a
    /// later block returns the deposit (up to Uniswap rounding).
    function test_patched_honestMintThenBurnNextBlock() public {
        _applyPatch();
        IVaultParams params = IVaultParams(VAULT);
        address alice = makeAddr("alice");
        (uint256 shares, uint256 in0, uint256 in1) = _honestMint(alice);
        emit log_named_decimal_uint("honest mint: shares", shares, 18);
        emit log_named_decimal_uint("honest mint: WETH in", in0, 18);
        emit log_named_decimal_uint("honest mint: ENS in", in1, 18);
        assertGt(shares, 0, "shares minted");
        assertEq(params.balanceOf(alice), shares, "alice holds the shares");

        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
        uint256 weth0 = IERC20(WETH_TOKEN).balanceOf(alice);
        uint256 ens0 = IERC20(ENS_TOKEN).balanceOf(alice);
        vm.prank(alice);
        (uint256 out0, uint256 out1,) = IArrakisVault(VAULT).burn(shares, alice);
        emit log_named_decimal_uint("honest burn (next block): WETH out", out0, 18);
        emit log_named_decimal_uint("honest burn (next block): ENS out", out1, 18);
        assertEq(params.balanceOf(alice), 0, "shares burned");
        assertEq(IERC20(WETH_TOKEN).balanceOf(alice), weth0 + out0, "WETH paid");
        assertEq(IERC20(ENS_TOKEN).balanceOf(alice), ens0 + out1, "ENS paid");
        assertApproxEqRel(out0, in0, 1e14, "WETH back");
        assertApproxEqRel(out1, in1, 1e14, "ENS back");
    }

    /// Fresh shares cannot be laundered through a transfer: the recipient inherits the
    /// mint block. Shares that were not minted this block still transfer and burn normally.
    function test_patched_freshSharesCannotBeBurnedViaTransfer() public {
        _applyPatch();
        IVaultParams params = IVaultParams(VAULT);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        (uint256 shares,,) = _honestMint(alice);

        vm.prank(alice);
        vm.expectRevert(bytes("burn in mint block"));
        IArrakisVault(VAULT).burn(shares, alice);

        vm.prank(alice);
        IERC20(VAULT).transfer(bob, shares);
        vm.prank(bob);
        vm.expectRevert(bytes("burn in mint block"));
        IArrakisVault(VAULT).burn(shares, bob);

        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
        vm.prank(bob);
        (uint256 out0, uint256 out1,) = IArrakisVault(VAULT).burn(shares, bob);
        emit log_named_decimal_uint("bob burn (next block): WETH out", out0, 18);
        emit log_named_decimal_uint("bob burn (next block): ENS out", out1, 18);
        assertEq(params.balanceOf(bob), 0, "bob burned the shares");
        assertGt(out0 + out1, 0, "bob paid out");
    }
}
