// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {BitBayExploiter, IVault, IERC20} from "./BitBayStableVault_exp.sol";

// Patch verification for the BitBay StableVault (UsdcDaiV4Vault, Polygon, Oct 2026) drain.
//
// The fix (patch/fix.diff) is the part of BitBay's post-incident commit ed85cad that removes this
// exploit's mechanism:
//   - _withdraw: the `if (liquidity == 0)` branch that paid the caller the vault's WHOLE DAI and
//     USDC balance is deleted; every withdrawal goes through the share-scaled path.
//   - _reposition: `if (newLiquidity > 0) { _modifyLiquidity(...); }` becomes
//     `require(newLiquidity > 0); _modifyLiquidity(...);`, so a reposition can no longer pull the
//     whole position out and leave it idle with liquidity == 0.
// patch/runtime/<address>.hex is the patched source compiled with the on-chain contract's exact
// compiler settings, immutables carried over; crypto-training's scripts/build-poc-patch.mjs builds
// it and the EVM Playground runs the same bytes in "Patched" mode.
//
// Run: _shared/run_poc.sh 2026-10-BitBayStableVault_exp -vv
//      (the PoC forks Polygon over a live RPC, see test/BitBayStableVault_exp.sol)

contract BitBayStableVaultPatchTest is Test {
    address constant DAI = 0x8f3Cf7ad23Cd3CaDbD9735AFf958023239c6A063;
    address constant USDC = 0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359;
    address constant VAULT = 0x048E88311ca84876aeA086125825492e2AF2e5A0;
    string constant PATCHED_RUNTIME = "patch/runtime/0x048e88311ca84876aea086125825492e2af2e5a0.hex";

    uint256 constant ATTACK_TS = 1791512622; // block 95204942 timestamp
    uint256 constant WORKING_CAPITAL = 110_000e18; // same stand-in for the flash loans as the PoC

    function setUp() public {
        vm.createSelectFork("https://polygon.drpc.org", 95204941); // same fork as the PoC
        vm.warp(ATTACK_TS);
        vm.label(VAULT, "UsdcDaiV4Vault");
    }

    function _applyPatch() internal {
        vm.etch(VAULT, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _newExploiter() internal returns (BitBayExploiter exploiter) {
        exploiter = new BitBayExploiter();
        deal(DAI, address(exploiter), WORKING_CAPITAL);
    }

    /// Control: on the original code the same attack sweeps the vault through the liquidity == 0 branch.
    function test_vulnerable_wholeVaultDrained() public {
        BitBayExploiter exploiter = _newExploiter();
        exploiter.attack(ATTACK_TS);

        (uint256 vaultDai,) = IVault(VAULT).getBalances();
        uint256 profit = IERC20(DAI).balanceOf(address(exploiter)) - WORKING_CAPITAL;
        emit log_named_uint("vulnerable: vault liquidity after", IVault(VAULT).liquidity());
        emit log_named_decimal_uint("vulnerable: vault DAI after", vaultDai, 18);
        emit log_named_decimal_uint("vulnerable: attacker net DAI profit", profit, 18);
        assertEq(IVault(VAULT).liquidity(), 0, "reposition left liquidity == 0");
        assertEq(vaultDai, 0, "vault DAI drained");
        assertGt(profit, 14_000e18, "attacker took the vault");
    }

    /// The patched vault: the same attack reverts in reposition(); the position and balances are untouched.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint128 liqBefore = IVault(VAULT).liquidity();
        (uint256 daiBefore, uint256 usdcBefore) = IVault(VAULT).getBalances();
        (int24 tlBefore, int24 tuBefore,) = IVault(VAULT).getPosition();

        BitBayExploiter exploiter = _newExploiter();
        vm.expectRevert(bytes("")); // require(newLiquidity > 0) in _reposition
        exploiter.attack(ATTACK_TS);

        (uint256 daiAfter, uint256 usdcAfter) = IVault(VAULT).getBalances();
        (int24 tlAfter, int24 tuAfter, uint128 liqAfter) = IVault(VAULT).getPosition();
        emit log_named_uint("patched: vault liquidity before", liqBefore);
        emit log_named_uint("patched: vault liquidity after", liqAfter);
        emit log_named_decimal_uint("patched: vault idle DAI after", daiAfter, 18);
        emit log_named_decimal_uint("patched: attacker DAI after", IERC20(DAI).balanceOf(address(exploiter)), 18);
        assertGt(liqBefore, 0, "precondition: live position");
        assertEq(liqAfter, liqBefore, "position untouched");
        assertEq(tlAfter, tlBefore, "range untouched");
        assertEq(tuAfter, tuBefore, "range untouched");
        assertEq(daiAfter, daiBefore, "vault DAI untouched");
        assertEq(usdcAfter, usdcBefore, "vault USDC untouched");
        assertEq(IERC20(DAI).balanceOf(address(exploiter)), WORKING_CAPITAL, "attacker gained nothing");
        assertEq(IVaultViews(VAULT).shares(address(exploiter)), 0, "no share was even minted");
    }

    /// The patched vault still serves honest users: a deposit is put to work and a full withdrawal
    /// returns the depositor's pro-rata slice through the share-scaled path.
    function test_patched_depositAndWithdrawStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 1_000e18;
        deal(DAI, alice, amount);

        uint128 liqBefore = IVault(VAULT).liquidity();
        uint256 totalBefore = IVaultViews(VAULT).totalShares();
        vm.startPrank(alice);
        IERC20(DAI).approve(VAULT, amount);
        IVault(VAULT).deposit(amount, ATTACK_TS);
        assertEq(IVaultViews(VAULT).shares(alice), amount, "shares minted 1:1");
        assertGt(IVault(VAULT).liquidity(), liqBefore, "deposit added liquidity");

        uint128 liqMid = IVault(VAULT).liquidity();
        IVault(VAULT).withdraw(amount, ATTACK_TS, false);
        vm.stopPrank();

        uint256 gotDai = IERC20(DAI).balanceOf(alice);
        uint256 gotUsdc = IERC20(USDC).balanceOf(alice);
        uint256 value = gotDai + gotUsdc * 1e12;
        emit log_named_decimal_uint("patched: alice DAI back", gotDai, 18);
        emit log_named_decimal_uint("patched: alice USDC back", gotUsdc, 6);
        emit log_named_decimal_uint("patched: alice value back (DAI+USDC)", value, 18);
        assertEq(IVaultViews(VAULT).shares(alice), 0, "shares burned");
        assertEq(IVaultViews(VAULT).totalShares(), totalBefore, "total shares restored");
        assertGt(IVault(VAULT).liquidity(), 0, "other holders' position stays live");
        assertLt(IVault(VAULT).liquidity(), liqMid, "only alice's slice was removed");
        assertApproxEqRel(value, amount, 0.01e18, "alice gets ~her 1000 DAI back");
    }
}

interface IVaultViews {
    function shares(address) external view returns (uint256);
    function totalShares() external view returns (uint256);
}
