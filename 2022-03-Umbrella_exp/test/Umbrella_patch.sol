// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Umbrella Network StakingRewards underflow (Mar 2022).
//
// The fix (patch/fix.diff): _withdraw() requires `_balances[user] >= amount`
// ("withdraw amount to high") before subtracting, which is the check Umbrella shipped
// in its redeployed Polar 2.0 StakingRewards (0xa67cbdad80c34e50f5de96730f658910f52b2f8c).
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/...) compiled with the on-chain contract's exact compiler settings,
// immutables carried over; it is built by crypto-training's scripts/build-poc-patch.mjs
// and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2022-03-Umbrella_exp --match-path test/Umbrella_patch.sol -vv

interface IStakingRewards {
    function stake(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function balanceOf(address account) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

interface IERC20Min {
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
}

IStakingRewards constant STAKING = IStakingRewards(0xB3FB1D01B07A706736Ca175f827e4F56021b85dE);
IERC20Min constant UNI_LP = IERC20Min(0xB1BbeEa2dA2905E6B0A30203aEf55c399C53D042);
uint256 constant DRAIN_AMOUNT = 8_792_873_290_680_252_648_282;

/// The DeFiHackLabs attack from test/Umbrella_exp.sol (an inline withdraw() with no
/// stake), moved into its own contract so it can run against both versions.
contract UmbrellaDrain {
    function run() external {
        STAKING.withdraw(DRAIN_AMOUNT);
    }
}

contract UmbrellaPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xb3fb1d01b07a706736ca175f827e4f56021b85de.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 14_421_983);
        vm.label(address(STAKING), "StakingRewards");
        vm.label(address(UNI_LP), "UniLP");
    }

    function _applyPatch() internal {
        vm.etch(address(STAKING), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code an unstaked caller drains the pool.
    function test_vulnerable_unstakedWithdrawDrainsPool() public {
        UmbrellaDrain attacker = new UmbrellaDrain();
        uint256 poolBefore = UNI_LP.balanceOf(address(STAKING));
        assertEq(STAKING.balanceOf(address(attacker)), 0, "attacker has no stake");

        attacker.run();

        emit log_named_decimal_uint("vulnerable: attacker UniLP", UNI_LP.balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("vulnerable: pool UniLP before", poolBefore, 18);
        emit log_named_decimal_uint("vulnerable: pool UniLP after", UNI_LP.balanceOf(address(STAKING)), 18);
        assertEq(UNI_LP.balanceOf(address(attacker)), DRAIN_AMOUNT, "attacker drained the pool");
        assertEq(UNI_LP.balanceOf(address(STAKING)), poolBefore - DRAIN_AMOUNT);
        // the accounting underflowed: the attacker now "owns" ~2^256 staked LP
        assertGt(STAKING.balanceOf(address(attacker)), type(uint128).max, "balance underflowed");
    }

    /// The patched contract: the same withdraw() reverts and the pool keeps its LP.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        UmbrellaDrain attacker = new UmbrellaDrain();
        uint256 poolBefore = UNI_LP.balanceOf(address(STAKING));
        uint256 supplyBefore = STAKING.totalSupply();

        vm.expectRevert(bytes("withdraw amount to high"));
        attacker.run();

        emit log_named_decimal_uint("patched: attacker UniLP", UNI_LP.balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("patched: pool UniLP", UNI_LP.balanceOf(address(STAKING)), 18);
        assertEq(UNI_LP.balanceOf(address(attacker)), 0, "attacker gets nothing");
        assertEq(UNI_LP.balanceOf(address(STAKING)), poolBefore, "pool keeps its LP");
        assertEq(STAKING.totalSupply(), supplyBefore, "totalSupply unchanged");
        assertEq(STAKING.balanceOf(address(attacker)), 0, "no underflowed balance");
    }

    /// The patch keeps staking working: a staker can withdraw exactly what it staked,
    /// in parts, and not one wei more.
    function test_patched_stakerCanWithdrawOwnStakeOnly() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 100 ether;
        deal(address(UNI_LP), alice, amount);
        uint256 supplyBefore = STAKING.totalSupply();
        uint256 poolBefore = UNI_LP.balanceOf(address(STAKING));

        vm.startPrank(alice);
        UNI_LP.approve(address(STAKING), amount);
        STAKING.stake(amount);
        assertEq(STAKING.balanceOf(alice), amount, "stake recorded");
        assertEq(STAKING.totalSupply(), supplyBefore + amount);

        STAKING.withdraw(40 ether);
        assertEq(STAKING.balanceOf(alice), 60 ether);
        assertEq(UNI_LP.balanceOf(alice), 40 ether);

        vm.expectRevert(bytes("withdraw amount to high"));
        STAKING.withdraw(60 ether + 1);

        STAKING.withdraw(60 ether);
        vm.stopPrank();

        assertEq(STAKING.balanceOf(alice), 0, "stake fully withdrawn");
        assertEq(UNI_LP.balanceOf(alice), amount, "alice got her LP back");
        assertEq(STAKING.totalSupply(), supplyBefore, "totalSupply restored");
        assertEq(UNI_LP.balanceOf(address(STAKING)), poolBefore, "other stakers' LP untouched");
    }
}
