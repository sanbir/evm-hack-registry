// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {
    ATTACKER,
    HELPER,
    WFLOW,
    ANKRFLOW,
    AFLOWEVMb,
    A_WFLOW,
    STAKING,
    FORK_BLOCK,
    ATTACK_CALLDATA
} from "./MoreMarkets_exp.sol";

// Patch verification for the More Markets (Flow EVM) WFLOW drain, Aug 2026.
//
// Every ANKRFLOW the helper posts as collateral is minted through Ankr's bonded path:
// FlowStakingPool.stakeBondsWithCode() converts the staked FLOW into shares with
// aFLOWEVMb.bondsToShares(), whose ratio is 1e18 at the fork block (the bond token was never
// used: zero supply), against ~0.8355e18 for ANKRFLOW itself. aFLOWEVMb.unlockShares() then
// hands those shares out as ANKRFLOW, so 1 FLOW mints 1 ANKRFLOW that Ankr's unstake, the
// UniV3 pool and the More Markets oracle all value at ~1.197 FLOW. Ankr governance had paused
// bond staking (EarnConfig.isBondStakingPaused() == true, stakeBonds() reverts), but the
// referral variant stakeBondsWithCode() lacked the bondStakingUnpaused modifier.
// The fix (patch/fix.diff): stakeBondsWithCode() gets the same bondStakingUnpaused guard.
//
// FlowStakingPool (0xFE81...287a) is a proxy; the test etches the patched implementation
// runtime (patch/runtime/<impl>.hex, built by patch/build-runtime.mjs from the verified
// Blockscout source with the on-chain compiler settings) over the implementation 0x213A...F5A6.
//
// Run offline: _shared/run_poc.sh 2026-08-MoreMarkets_exp --match-path test/MoreMarkets_patch.sol -vv

address constant STAKING_IMPL = 0x213A1525C30b86B9668a0c98fD177b3d3aF1f5A6;

interface IStakingPoolMin {
    function stakeBonds() external payable;
    function stakeBondsWithCode(bytes32 code) external payable;
    function stakeCertsWithCode(bytes32 code) external payable;
}

interface IBondMin {
    function unlockShares(uint256 shares) external;
    function bondsToShares(uint256 amount) external view returns (uint256);
}

interface ICertMin {
    function bondsToShares(uint256 amount) external view returns (uint256);
    function sharesToBonds(uint256 amount) external view returns (uint256);
}

contract MoreMarketsPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x213a1525c30b86b9668a0c98fd177b3d3af1f5a6.hex";
    bytes constant PAUSED = bytes("LiquidTokenStakingPool: bond staking is paused");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8562", FORK_BLOCK);
        vm.label(HELPER, "Attack helper");
        vm.label(AFLOWEVMb, "aFLOWEVMb");
        vm.label(ANKRFLOW, "ANKRFLOW");
        vm.label(STAKING, "FlowStakingPool");
        vm.label(STAKING_IMPL, "FlowStakingPool impl");
        vm.label(A_WFLOW, "mFlowWFLOW");
    }

    function _applyPatch() internal {
        vm.etch(STAKING_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attack() internal returns (bool ok) {
        vm.prank(ATTACKER, ATTACKER);
        (ok,) = HELPER.call(ATTACK_CALLDATA);
    }

    /// Control: on the original code the helper empties the WFLOW reserve.
    function test_vulnerable_drainsWflowReserve() public {
        uint256 reserveBefore = IERC20(WFLOW).balanceOf(A_WFLOW);
        uint256 nativeBefore = HELPER.balance;
        assertTrue(_attack(), "attack should succeed on the original code");
        uint256 reserveAfter = IERC20(WFLOW).balanceOf(A_WFLOW);
        emit log_named_decimal_uint("vulnerable: mFlowWFLOW reserve before", reserveBefore, 18);
        emit log_named_decimal_uint("vulnerable: mFlowWFLOW reserve after", reserveAfter, 18);
        emit log_named_decimal_uint("vulnerable: helper native FLOW gained", HELPER.balance - nativeBefore, 18);
        assertEq(reserveAfter, 0, "reserve emptied");
        assertGt(HELPER.balance - nativeBefore, 9_000_000 ether, "helper keeps > 9M FLOW");
    }

    /// Control: bond staking is paused, yet stakeBondsWithCode mints 1 ANKRFLOW per FLOW,
    /// and each of those ANKRFLOW is worth ~1.197 FLOW.
    function test_vulnerable_pausedBondStakeMintsUnderpricedShares() public {
        address user = makeAddr("user");
        vm.deal(user, 2000 ether);
        vm.startPrank(user);
        vm.expectRevert(PAUSED);
        IStakingPoolMin(STAKING).stakeBonds{value: 1000 ether}();
        IStakingPoolMin(STAKING).stakeBondsWithCode{value: 1000 ether}(bytes32(0));
        uint256 shares = IBondMin(AFLOWEVMb).bondsToShares(IERC20(AFLOWEVMb).balanceOf(user));
        IBondMin(AFLOWEVMb).unlockShares(shares);
        vm.stopPrank();
        uint256 got = IERC20(ANKRFLOW).balanceOf(user);
        uint256 worth = ICertMin(ANKRFLOW).sharesToBonds(got);
        emit log_named_decimal_uint("vulnerable: ANKRFLOW for 1000 FLOW via stakeBondsWithCode", got, 18);
        emit log_named_decimal_uint("vulnerable: those ANKRFLOW are worth (FLOW)", worth, 18);
        assertEq(got, 1000 ether, "one share per FLOW");
        assertGt(worth, 1190 ether, "worth ~19.7% more than was staked");
    }

    /// The patched code: the same attack reverts and nothing leaves the reserve.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 reserveBefore = IERC20(WFLOW).balanceOf(A_WFLOW);
        uint256 nativeBefore = HELPER.balance;
        uint256 ankrSupplyBefore = IERC20(ANKRFLOW).totalSupply();
        uint256 bondSupplyBefore = IERC20(AFLOWEVMb).totalSupply();

        vm.prank(ATTACKER, ATTACKER);
        (bool ok, bytes memory ret) = HELPER.call(ATTACK_CALLDATA);
        emit log_named_uint("patched: attack call succeeded (1) / reverted (0)", ok ? 1 : 0);
        emit log_named_bytes("patched: revert data", ret);
        emit log_named_decimal_uint("patched: mFlowWFLOW reserve after", IERC20(WFLOW).balanceOf(A_WFLOW), 18);

        assertFalse(ok, "attack must revert");
        assertEq(IERC20(WFLOW).balanceOf(A_WFLOW), reserveBefore, "WFLOW reserve untouched");
        assertEq(HELPER.balance, nativeBefore, "helper gains no FLOW");
        assertEq(IERC20(ANKRFLOW).totalSupply(), ankrSupplyBefore, "no ANKRFLOW minted");
        assertEq(IERC20(AFLOWEVMb).totalSupply(), bondSupplyBefore, "no aFLOWEVMb minted");
    }

    /// The paused bond path is now closed through both entry points.
    function test_patched_stakeBondsWithCodeHonorsPause() public {
        _applyPatch();
        address user = makeAddr("user");
        vm.deal(user, 2000 ether);
        vm.startPrank(user);
        vm.expectRevert(PAUSED);
        IStakingPoolMin(STAKING).stakeBonds{value: 1000 ether}();
        vm.expectRevert(PAUSED);
        IStakingPoolMin(STAKING).stakeBondsWithCode{value: 1000 ether}(bytes32(uint256(1)));
        vm.stopPrank();
        assertEq(IERC20(AFLOWEVMb).balanceOf(user), 0);
        assertEq(user.balance, 2000 ether, "FLOW stays with the user");
    }

    /// Honest staking through the referral entry point still works at the certificate ratio.
    function test_patched_stakeCertsWithCodeStillWorks() public {
        _applyPatch();
        address user = makeAddr("user");
        uint256 amount = 1000 ether;
        vm.deal(user, amount);
        vm.prank(user);
        IStakingPoolMin(STAKING).stakeCertsWithCode{value: amount}(bytes32(uint256(1)));
        uint256 got = IERC20(ANKRFLOW).balanceOf(user);
        uint256 worth = ICertMin(ANKRFLOW).sharesToBonds(got);
        emit log_named_decimal_uint("patched: ANKRFLOW for 1000 FLOW via stakeCertsWithCode", got, 18);
        emit log_named_decimal_uint("patched: those ANKRFLOW are worth (FLOW)", worth, 18);
        assertEq(got, ICertMin(ANKRFLOW).bondsToShares(amount), "shares at the certificate ratio");
        assertApproxEqAbs(worth, amount, 2, "worth what was staked");
    }
}
