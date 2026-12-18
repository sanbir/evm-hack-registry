// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "./PerpPair_exp.sol";

// Patch verification for the Denaria PerpPair exploit (Linea, Apr 2026).
//
// The fix (patch/fix.diff): getLpLiquidityBalance() computes each LP leg as a signed
// value and clamps a negative leg to 0, instead of casting it straight to uint256.
// After the attacker's trade a rounding drift leaves the stable-only LP's asset leg
// slightly negative; the bare cast wrapped it to a huge uint256 and the cap turned that
// into the whole asset side of the pool. This is the change Denaria made in its own codebase
// (denaria-finance/denaria-perp-arbitrum commit df7409e7).
//
// patch/runtime/<address>.hex is patch/src/src/perpModules/internalPerpLogic.sol compiled
// by patch/build-runtime.py with the exact standard-json settings of the Lineascan
// verification (the same settings reproduce the deployed runtime), immutables carried over.
//
// Run offline: _shared/run_poc.sh 2026-04-PerpPair_exp --match-path test/PerpPair_patch.sol -vv

interface IPerpPairView {
    function getLpLiquidityBalance(
        address user
    ) external view returns (uint256 lpStableBalance, uint256 lpAssetBalance);
    function globalLiquidityStable() external view returns (uint256);
    function globalLiquidityAsset() external view returns (uint256);
    function removeLiquidity(
        uint256 liquidityStableToRemove,
        uint256 liquidityAssetToRemove,
        uint256 maxFeeValue,
        bytes calldata unverifiedReport
    ) external;
}

contract PerpPairPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xb68396dd4230253d27589e2004ac37389836ae17.hex";
    IERC20 constant usdc = IERC20(LINEA_USDC);
    IPerpPair constant pair = IPerpPair(PERP_PAIR);
    IPerpPairView constant pairView = IPerpPairView(PERP_PAIR);
    IPerpCollateralVault constant vault = IPerpCollateralVault(COLLATERAL_VAULT);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8554", 30_067_820);
        vm.roll(30_067_821);
        vm.warp(1_775_380_033);
        vm.label(PERP_PAIR, "PerpPair");
        vm.label(COLLATERAL_VAULT, "Perp collateral vault");
        vm.label(LINEA_USDC, "USDC");
        vm.label(AAVE_POOL, "Aave V3 Pool");
    }

    function _applyPatch() internal {
        vm.etch(PERP_PAIR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _runAttack() internal returns (uint256 attackerGain) {
        uint256 before = usdc.balanceOf(ATTACKER);
        // CREATE2: the fork state already has code at this test's first CREATE address.
        PerpPairAttackCoordinator coordinator = new PerpPairAttackCoordinator{salt: bytes32(uint256(0xdead))}(ATTACKER);
        vm.prank(ATTACKER);
        coordinator.run();
        attackerGain = usdc.balanceOf(ATTACKER) - before;
    }

    /// Control: on the deployed code the same attack drains the shared vault.
    function test_vulnerable_drainsVault() public {
        uint256 vaultBefore = usdc.balanceOf(COLLATERAL_VAULT);
        uint256 gain = _runAttack();
        emit log_named_decimal_uint("vulnerable: attacker USDC profit", gain, 6);
        emit log_named_decimal_uint("vulnerable: vault USDC before", vaultBefore, 6);
        emit log_named_decimal_uint("vulnerable: vault USDC after", usdc.balanceOf(COLLATERAL_VAULT), 6);
        assertGt(gain, 165_000e6, "vulnerable PerpPair should be drained");
        assertLt(usdc.balanceOf(COLLATERAL_VAULT), 1e6, "vault left with dust");
    }

    /// Patched: the first LP's realizePnL() books a small loss instead of +183,283, the
    /// exploit's own `require(pnlSign, "expected positive PnL")` reverts and the whole
    /// transaction (flash loan included) unwinds. The vault keeps every USDC.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 vaultBefore = usdc.balanceOf(COLLATERAL_VAULT);
        uint256 attackerBefore = usdc.balanceOf(ATTACKER);
        PerpPairAttackCoordinator coordinator = new PerpPairAttackCoordinator{salt: bytes32(uint256(0xdead))}(ATTACKER);
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("expected positive PnL"));
        coordinator.run();
        emit log_named_decimal_uint("patched: vault USDC before", vaultBefore, 6);
        emit log_named_decimal_uint("patched: vault USDC after", usdc.balanceOf(COLLATERAL_VAULT), 6);
        assertEq(usdc.balanceOf(COLLATERAL_VAULT), vaultBefore, "vault keeps its USDC");
        assertEq(usdc.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
    }

    /// Same state, both versions: after the attack's round-1 LP deposit and 100,000 long,
    /// the stable-only LP's asset leg is negative. The deployed code reports the pool's whole
    /// asset side for it; the patched code reports 0. Realizing PnL in that state gives
    /// +183,283 on the deployed code and a ~19.6 loss on the patched code.
    function test_patched_negativeLegClampedToZero() public {
        PerpLpHelper lp = new PerpLpHelper{salt: bytes32(uint256(1))}(address(this));
        PerpTraderHelper trader = new PerpTraderHelper{salt: bytes32(uint256(2))}(address(this));
        deal(LINEA_USDC, address(lp), 30_000e6);
        deal(LINEA_USDC, address(trader), 15_000e6);
        lp.addLiquidityRound(30_000e6, 20_000e18);
        trader.tradeRound(15_000e6, 100_000e18);

        uint256 snap = vm.snapshotState();
        uint256 globalAsset = pairView.globalLiquidityAsset();
        (uint256 vStable, uint256 vAsset) = pairView.getLpLiquidityBalance(address(lp));
        vm.prank(address(lp));
        (uint256 vPnl, bool vSign) = pair.realizePnL("");
        emit log_named_decimal_uint("pool asset liquidity (vAsset)", globalAsset, 18);
        emit log_named_decimal_uint("vulnerable: LP asset leg", vAsset, 18);
        emit log_named_decimal_uint("vulnerable: LP stable leg", vStable, 18);
        emit log_named_decimal_uint("vulnerable: LP realized PnL (+)", vPnl, 18);
        assertEq(vAsset, globalAsset, "deployed code: LP owns the whole asset side");
        assertTrue(vSign && vPnl > 180_000e18, "deployed code: fabricated profit");

        vm.revertToState(snap);
        _applyPatch();
        (uint256 pStable, uint256 pAsset) = pairView.getLpLiquidityBalance(address(lp));
        vm.prank(address(lp));
        (uint256 pPnl, bool pSign) = pair.realizePnL("");
        emit log_named_decimal_uint("patched: LP asset leg", pAsset, 18);
        emit log_named_decimal_uint("patched: LP stable leg", pStable, 18);
        emit log_named_decimal_uint("patched: LP realized PnL (-)", pPnl, 18);
        assertEq(pAsset, 0, "patched: negative asset leg clamped to 0");
        assertEq(pStable, vStable, "patched: positive stable leg unchanged");
        assertTrue(!pSign && pPnl < 100e18, "patched: a small loss, no profit");
    }

    /// Honest flow: an LP deposit and a normal-size trade give exactly the same LP balance
    /// on both versions (the clamp only touches negative legs), and on the patched code the
    /// LP can still remove its liquidity, realize its PnL and withdraw collateral.
    function test_patched_honestLpFlowUnchanged() public {
        address alice = makeAddr("alice"); // LP
        address bob = makeAddr("bob"); // trader
        deal(LINEA_USDC, alice, 30_000e6);
        deal(LINEA_USDC, bob, 2_000e6);
        uint256[] memory amounts = new uint256[](1);
        vm.startPrank(alice);
        usdc.approve(COLLATERAL_VAULT, 30_000e6);
        amounts[0] = 30_000e6;
        vault.addCollateral(amounts);
        pair.addLiquidity(15_000e18, 0.1e18, 0, ""); // both legs: 15,000 vUSD + 0.1 vAsset
        vm.stopPrank();
        vm.startPrank(bob);
        usdc.approve(COLLATERAL_VAULT, 2_000e6);
        amounts[0] = 2_000e6;
        vault.addCollateral(amounts);
        pair.trade(true, 5_000e18, 0, 0, address(0), 10, "");
        vm.stopPrank();

        uint256 snap = vm.snapshotState();
        (uint256 vStable, uint256 vAsset) = pairView.getLpLiquidityBalance(alice);
        vm.revertToState(snap);
        _applyPatch();
        (uint256 pStable, uint256 pAsset) = pairView.getLpLiquidityBalance(alice);
        emit log_named_decimal_uint("LP stable leg (both versions)", pStable, 18);
        emit log_named_decimal_uint("LP asset leg (both versions)", pAsset, 18);
        assertEq(pStable, vStable, "same stable leg");
        assertEq(pAsset, vAsset, "same asset leg");
        assertGt(pAsset, 0, "positive asset leg");

        vm.startPrank(alice);
        pairView.removeLiquidity(pStable, pAsset, 0, "");
        (uint256 pnl, bool sign) = pair.realizePnL("");
        uint256 coll = vault.userCollateral(alice);
        vault.removeCollateral(coll / 2, "");
        vm.stopPrank();
        emit log_named_decimal_uint(sign ? "LP realized PnL (+)" : "LP realized PnL (-)", pnl, 18);
        emit log_named_decimal_uint("LP withdrew USDC", usdc.balanceOf(alice), 6);
        assertEq(usdc.balanceOf(alice), coll / 2 / 1e12, "LP withdrew half its collateral");
    }
}
