// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import "forge-std/Test.sol";
import {IERC20, IBalancerVault} from "../interface.sol";
import {AttackerC} from "./BalancerV2_exp.sol";

// Patch verification for the Balancer V2 ComposableStablePool rounding drain (Nov 2025).
//
// The fix (patch/fix.diff): in GIVEN_OUT swaps the pool upscales the requested amount out
// with FixedPoint.mulUp instead of mulDown (BaseGeneralPool._swapGivenOut for token<->token
// swaps, and the GIVEN_OUT branch of ComposableStablePool._swapWithBpt for BPT swaps), so the
// amount in is always quoted for at least what leaves the pool. The patched runtimes in
// patch/runtime/<address>.hex are the patched sources (patch/src/...) compiled with the
// on-chain pools' exact compiler settings, immutables carried over; they are built by
// crypto-training's scripts/build-poc-patch.mjs and are the same code the EVM Playground
// runs in "Patched" mode. Both attacked pools run the same verified source.
//
// Run offline: _shared/run_poc.sh 2025-11-BalancerV2_exp --match-path test/BalancerV2_patch.sol -vv

address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
address constant VAULT = 0xBA12222222228d8Ba445958a75a0704d566BF2C8;
address constant OSETH_WETH = 0xDACf5Fa19b1f720111609043ac67A9818262850c;
address constant WSTETH_WETH = 0x93d199263632a4EF4Bb438F1feB99e57b4b5f0BD;
address constant OSTOKEN = 0xf1C9acDc66974dFB6dEcB12aA385b9cD01190E38;
address constant WSTETH = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
address constant BENEFICIARY = 0xAa760D53541d8390074c61DEFeaba314675b8e3f;

interface IPoolId {
    function getPoolId() external view returns (bytes32);
}

contract BalancerV2PatchTest is Test {
    string constant PATCHED_OSETH = "patch/runtime/0xdacf5fa19b1f720111609043ac67a9818262850c.hex";
    string constant PATCHED_WSTETH = "patch/runtime/0x93d199263632a4ef4bb438f1feb99e57b4b5f0bd.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 23717397 - 1);
        vm.label(OSETH_WETH, "osETH/wETH pool");
        vm.label(WSTETH_WETH, "wstETH/wETH pool");
        vm.label(VAULT, "Vault");
    }

    function _applyPatch() internal {
        vm.etch(OSETH_WETH, vm.parseBytes(vm.trim(vm.readFile(PATCHED_OSETH))));
        vm.etch(WSTETH_WETH, vm.parseBytes(vm.trim(vm.readFile(PATCHED_WSTETH))));
    }

    function _poolBalances(address pool) internal view returns (uint256[] memory balances) {
        (, balances,) = _vault().getPoolTokens(IPoolId(pool).getPoolId());
    }

    function _vault() internal pure returns (IVaultView) {
        return IVaultView(VAULT);
    }

    /// The fork state already has code at this test's first CREATE address (the original PoC's
    /// own testPoC() fails with CreateCollision), so the unchanged AttackerC is deployed with CREATE2.
    function _deployAttacker() internal returns (AttackerC) {
        return new AttackerC{salt: keccak256("balancer-v2-patch")}();
    }

    /// Control: the unpatched pools are drained (same attack, same fork block, same parameters).
    function test_vulnerable_drainsBothPools() public {
        uint256 wethBefore = IERC20(WETH).balanceOf(BENEFICIARY);
        AttackerC attC = _deployAttacker();
        attC.attack(OSETH_WETH, 67000, 30);
        attC.withdraw(OSETH_WETH);
        attC.attack(WSTETH_WETH, 100000000000, 25);
        attC.withdraw(WSTETH_WETH);
        uint256 gained = IERC20(WETH).balanceOf(BENEFICIARY) - wethBefore;
        emit log_named_decimal_uint("vulnerable: beneficiary WETH gained", gained, 18);
        emit log_named_decimal_uint("vulnerable: beneficiary osToken", IERC20(OSTOKEN).balanceOf(BENEFICIARY), 18);
        emit log_named_decimal_uint("vulnerable: beneficiary wstETH", IERC20(WSTETH).balanceOf(BENEFICIARY), 18);
        assertGt(gained, 6_000 ether, "vulnerable pools should be drained");
    }

    /// The patched pools: the same batchSwap reverts and both pools keep every token.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[] memory os0 = _poolBalances(OSETH_WETH);
        uint256[] memory st0 = _poolBalances(WSTETH_WETH);
        uint256 wethBefore = IERC20(WETH).balanceOf(BENEFICIARY);

        AttackerC attC = _deployAttacker();
        vm.expectRevert(bytes("BAL#001"));
        attC.attack(OSETH_WETH, 67000, 30);
        vm.expectRevert(bytes("BAL#001"));
        attC.attack(WSTETH_WETH, 100000000000, 25);

        uint256[] memory os1 = _poolBalances(OSETH_WETH);
        uint256[] memory st1 = _poolBalances(WSTETH_WETH);
        for (uint256 i = 0; i < os0.length; i++) {
            assertEq(os1[i], os0[i], "osETH/wETH pool balances unchanged");
            assertEq(st1[i], st0[i], "wstETH/wETH pool balances unchanged");
        }
        assertEq(IERC20(WETH).balanceOf(BENEFICIARY), wethBefore, "beneficiary gets nothing");
        emit log_named_decimal_uint("patched: osETH/wETH pool WETH", os1[0], 18);
        emit log_named_decimal_uint("patched: osETH/wETH pool osToken", os1[2], 18);
        emit log_named_decimal_uint("patched: wstETH/wETH pool wstETH", st1[0], 18);
        emit log_named_decimal_uint("patched: wstETH/wETH pool WETH", st1[2], 18);
    }

    function _swap(IBalancerVault.SwapKind kind, address assetIn, address assetOut, uint256 amount)
        internal
        returns (uint256 amountCalculated, uint256 paid, uint256 received)
    {
        address user = makeAddr("trader");
        deal(WETH, user, 100 ether);
        uint256 inBefore = IERC20(assetIn).balanceOf(user);
        uint256 outBefore = IERC20(assetOut).balanceOf(user);
        vm.startPrank(user);
        IERC20(WETH).approve(VAULT, type(uint256).max);
        amountCalculated = IBalancerVault(VAULT).swap(
            IBalancerVault.SingleSwap({
                poolId: IPoolId(OSETH_WETH).getPoolId(),
                kind: kind,
                assetIn: assetIn,
                assetOut: assetOut,
                amount: amount,
                userData: bytes("")
            }),
            IBalancerVault.FundManagement({
                sender: user, fromInternalBalance: false, recipient: payable(user), toInternalBalance: false
            }),
            kind == IBalancerVault.SwapKind.GIVEN_OUT ? type(uint256).max : 0,
            block.timestamp
        );
        vm.stopPrank();
        paid = inBefore - IERC20(assetIn).balanceOf(user);
        received = IERC20(assetOut).balanceOf(user) - outBefore;
    }

    /// The patched pool still trades normally. A GIVEN_OUT swap (WETH -> exactly 10 osToken) delivers
    /// the requested amount and costs at most 1 wei more than on the original code (the rounding now
    /// favors the pool); a GIVEN_IN swap, which the fix does not touch, quotes exactly as before.
    function test_patched_swapsStillWork() public {
        uint256 snap = vm.snapshotState();
        (uint256 outInVuln,,) = _swap(IBalancerVault.SwapKind.GIVEN_OUT, WETH, OSTOKEN, 10 ether + 17);
        (uint256 inOutVuln,,) = _swap(IBalancerVault.SwapKind.GIVEN_IN, WETH, OSTOKEN, 10 ether);
        vm.revertToState(snap);

        _applyPatch();
        (uint256 outIn, uint256 paid, uint256 received) =
            _swap(IBalancerVault.SwapKind.GIVEN_OUT, WETH, OSTOKEN, 10 ether + 17);
        assertEq(received, 10 ether + 17, "GIVEN_OUT delivers the exact amount out");
        assertEq(paid, outIn, "trader pays the quoted amount in");
        assertGe(outIn, outInVuln, "patched quote is never cheaper");
        assertLe(outIn, outInVuln + 1, "patched quote differs by at most 1 wei");
        emit log_named_uint("GIVEN_OUT amount in, original (wei)", outInVuln);
        emit log_named_uint("GIVEN_OUT amount in, patched  (wei)", outIn);

        (uint256 inOut,, uint256 got) = _swap(IBalancerVault.SwapKind.GIVEN_IN, WETH, OSTOKEN, 10 ether);
        assertEq(inOut, inOutVuln, "GIVEN_IN path unchanged");
        assertEq(got, inOut, "trader receives the quoted amount out");
        emit log_named_decimal_uint("GIVEN_IN 10 WETH -> osToken (patched = original)", inOut, 18);
    }
}

interface IVaultView {
    function getPoolTokens(bytes32 poolId)
        external
        view
        returns (address[] memory tokens, uint256[] memory balances, uint256 lastChangeBlock);
}
