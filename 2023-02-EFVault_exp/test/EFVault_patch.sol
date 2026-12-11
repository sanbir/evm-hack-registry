// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import "forge-std/Test.sol";

// Patch verification for the EFVault / ENF USDC vault drain (Feb 2023).
//
// Root cause: the v4 EFVault logic (0x80cB73...) was installed behind the ENF proxy with a
// different storage order than the v3 logic it replaced (0x582010...): v4 inserted
// `assetDecimal` in the slot where v3 kept `maxDeposit` (5,000,000 USDC = 5e12), so
// assetsPerShare() multiplied every share price by 5e12 instead of 1e6.
//
// The fix (patch/fix.diff): maxDeposit / maxWithdraw / paused go back to their v3 slots,
// whiteList is appended after them, and assetsPerShare() uses a fixed 1e24 precision (the
// only assetDecimal value for which redeem() agrees with withdraw()). The patched runtime in
// patch/runtime/<address>.hex is the patched source compiled with the on-chain contract's
// exact settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the
// same code the EVM Playground runs in "Patched" mode. The ENF proxy delegatecalls into it.
//
// Run offline: _shared/run_poc.sh 2023-02-EFVault_exp --match-path test/EFVault_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function totalSupply() external view returns (uint256);
}

interface IENFVault is IERC20Min {
    function redeem(uint256 shares, address receiver) external returns (uint256 assets);
    function withdraw(uint256 assets, address receiver) external returns (uint256 shares);
    function deposit(uint256 assets, address receiver) external returns (uint256 shares);
    function maxDeposit() external view returns (uint256);
    function maxWithdraw() external view returns (uint256);
    function paused() external view returns (bool);
    function controller() external view returns (address);
}

interface IEFController {
    function totalAssets(bool fetch) external view returns (uint256);
}

contract EFVaultPatchTest is Test {
    IENFVault constant ENF = IENFVault(0xBDB515028A6fA6CD1634B5A9651184494aBfD336); // proxy (share token)
    address constant LOGIC = 0x80cB73074A6965F60DF59BF8fA3CE398Ffa2702c; // EFVault v4 logic
    IERC20Min constant USDC = IERC20Min(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    IEFController constant CONTROLLER = IEFController(0xf491AfE5101b2eE8abC1272FA8E2f85d68828396);
    address constant EXPLOITER = 0x8B5A8333eC272c9Bca1E43F4d009E9B2FAd5EFc9;
    uint256 constant SHARES = 676_562; // the dust ENF the attacker redeemed
    uint256 constant STOLEN = 3_436_919_309_773; // USDC the attack delivered (raw, 6 decimals)
    string constant PATCHED_RUNTIME = "patch/runtime/0x80cb73074a6965f60df59bf8fa3ce398ffa2702c.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 16_696_239);
        vm.label(address(ENF), "ENF (proxy)");
        vm.label(LOGIC, "EFVault logic");
        vm.label(address(CONTROLLER), "Controller");
    }

    function _applyPatch() internal {
        vm.etch(LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The attack from test/EFVault_exp.sol: give this contract 1e18 wei of ENF with deal()
    /// and redeem 676,562 wei of it to the exploiter, with tx.origin == msg.sender.
    function _attack() internal returns (uint256 gain, uint256 vaultBefore, uint256 vaultAfter) {
        vaultBefore = CONTROLLER.totalAssets(false);
        uint256 before = USDC.balanceOf(EXPLOITER);
        deal(address(ENF), address(this), 1e18);
        vm.startPrank(address(this), address(this));
        ENF.redeem(SHARES, EXPLOITER);
        vm.stopPrank();
        gain = USDC.balanceOf(EXPLOITER) - before;
        vaultAfter = CONTROLLER.totalAssets(false);
    }

    /// Control: on the original v4 logic the dust shares pay out ~3.44M USDC.
    function test_vulnerable_redeemDrainsVault() public {
        (uint256 gain, uint256 vaultBefore, uint256 vaultAfter) = _attack();
        emit log_named_decimal_uint("vulnerable: exploiter received USDC", gain, 6);
        emit log_named_decimal_uint("vulnerable: vault assets before", vaultBefore, 6);
        emit log_named_decimal_uint("vulnerable: vault assets after", vaultAfter, 6);
        assertEq(gain, STOLEN, "vulnerable redeem pays out 3,436,919.309773 USDC");
        assertGt(vaultBefore - vaultAfter, 3_400_000e6, "vault loses ~3.44M USDC");
    }

    /// Patched: the same redeem pays only what 676,562 wei of ENF is worth (< 1 USDC).
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 honest = SHARES * CONTROLLER.totalAssets(false) / ENF.totalSupply();
        (uint256 gain, uint256 vaultBefore, uint256 vaultAfter) = _attack();
        emit log_named_decimal_uint("patched: honest value of the shares", honest, 6);
        emit log_named_decimal_uint("patched: exploiter received USDC", gain, 6);
        emit log_named_decimal_uint("patched: vault assets before", vaultBefore, 6);
        emit log_named_decimal_uint("patched: vault assets after", vaultAfter, 6);
        assertLe(gain, honest, "exploiter gets at most the shares' honest value");
        assertLt(gain, 1e6, "less than 1 USDC");
        assertLt(vaultBefore - vaultAfter, 10e6, "vault loses less than 10 USDC (value paid + rounding)");
    }

    /// Patched: the v3 values are read back from their own slots (the v4 layout read the
    /// old maxDeposit as assetDecimal and the old `paused` flag as maxDeposit = 0).
    function test_patched_v3SlotsReadBackCorrectly() public {
        assertEq(ENF.maxDeposit(), 0, "vulnerable layout: maxDeposit reads v3's paused slot");
        _applyPatch();
        assertEq(ENF.maxDeposit(), 5_000_000e6, "patched: v3's 5M USDC deposit cap");
        assertEq(ENF.maxWithdraw(), 5_000_000e6, "patched: v3's 5M USDC withdraw cap");
        assertFalse(ENF.paused(), "patched: not paused");
    }

    /// Patched: redeem(shares) and withdraw(assets) now price ENF identically. Alice redeems
    /// shares for A USDC; from the same state, withdrawing A USDC burns the same shares.
    function test_patched_redeemMatchesWithdraw() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 shares = ENF.totalSupply() / 100; // 1% of the supply
        deal(address(ENF), alice, shares, true);

        uint256 snap = vm.snapshotState();
        uint256 usdcBefore = USDC.balanceOf(alice);
        vm.prank(alice, alice);
        uint256 assets = ENF.redeem(shares, alice);
        uint256 received = USDC.balanceOf(alice) - usdcBefore;
        emit log_named_uint("patched: alice redeemed shares", shares);
        emit log_named_decimal_uint("patched: redeem() assets", assets, 6);
        emit log_named_decimal_uint("patched: alice received USDC", received, 6);
        assertEq(ENF.balanceOf(alice), 0, "all shares burned");
        assertGt(received, assets * 99 / 100, "alice gets her assets minus the ~0.1% fee and slippage");
        assertLe(received, assets, "never more than redeem() priced");

        vm.revertToState(snap);
        vm.prank(alice, alice);
        uint256 burned = ENF.withdraw(assets, alice);
        emit log_named_uint("patched: withdraw(assets) burned shares", burned);
        assertApproxEqAbs(burned, shares, 2, "withdraw(assets) burns the shares redeem(shares) took");
    }
}
