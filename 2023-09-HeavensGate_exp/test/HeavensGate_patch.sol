// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./2023-09-HeavensGate.sol"; // HeavensGateExploit: the attack of testExploit1 as a standalone contract

// Patch verification for the Heavens Gate (HATE, Sep 2023) staking exploit.
//
// The fix (patch/fix.diff), two lines in HATEStaking:
//   1. stake() calls rebase() BEFORE pulling the user's HATE in, so the next epoch's
//      `distribute` (HATE balance - circulating sHATE) no longer counts the fresh deposit
//      as reward;
//   2. rebase() moves epoch.end past block.timestamp in one step, so a lagging epoch
//      can be caught up only once: one rebase per epoch, not one per stake/unstake call.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/contracts/Staking.sol) compiled with the on-chain contract's exact compiler
// settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2023-09-HeavensGate_exp --match-path test/HeavensGate_patch.sol -vv

interface IHATEStaking {
    function stake(address _to, uint256 _amount) external;
    function unstake(address _to, uint256 _amount, bool _rebase) external;
    function rebase() external;
    function epoch() external view returns (uint256 length, uint256 number, uint256 end, uint256 distribute);
}

contract HeavensGatePatchTest is Test {
    IERC20 constant HATE = IERC20(0x7b768470590B8A0d28fC714d0A70754d556D14eD);
    IERC20 constant WETH_TOKEN = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    address constant PAIR = 0x738dab4AF8D21b7aafb73545D79D3B4831eE79dA;
    IHATEStaking constant STAKING = IHATEStaking(0x8EBd6c7D2B79CA4Dc5FBdEc239a8Bb0F214212b8);
    IsHATE constant SHATE = IsHATE(0xf829d7014Db17D6DCe448bE958c7e4983cdb1F77);

    string constant PATCHED_RUNTIME = "patch/runtime/0x8ebd6c7d2b79ca4dc5fbdec239a8bb0f214212b8.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545");
        vm.rollFork(18_069_528 - 1); // same block as testExploit1
        vm.label(address(HATE), "HATE");
        vm.label(address(WETH_TOKEN), "WETH");
        vm.label(PAIR, "Uniswap HATE");
        vm.label(address(STAKING), "HATEStaking");
        vm.label(address(SHATE), "sHATE");
    }

    function _applyPatch() internal {
        vm.etch(address(STAKING), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the original HATEStaking is drained (same attack, same fork block).
    function test_vulnerable_exploitDrainsPool() public {
        uint256 pairWethBefore = WETH_TOKEN.balanceOf(PAIR);
        uint256 stakingHateBefore = HATE.balanceOf(address(STAKING));
        HeavensGateExploit exploit = new HeavensGateExploit();
        exploit.attack();
        uint256 profit = WETH_TOKEN.balanceOf(address(exploit));
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair WETH before", pairWethBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WETH after", WETH_TOKEN.balanceOf(PAIR), 18);
        emit log_named_decimal_uint("vulnerable: staking HATE before", stakingHateBefore, 9);
        emit log_named_decimal_uint("vulnerable: staking HATE after", HATE.balanceOf(address(STAKING)), 9);
        assertGt(profit, 6 ether, "vulnerable staking should be exploitable");
    }

    /// The patched contract: the same attack cannot even repay its flash loan and reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairWethBefore = WETH_TOKEN.balanceOf(PAIR);
        uint256 pairHateBefore = HATE.balanceOf(PAIR);
        uint256 stakingHateBefore = HATE.balanceOf(address(STAKING));
        uint256 circulatingBefore = SHATE.circulatingSupply();

        HeavensGateExploit exploit = new HeavensGateExploit();
        vm.expectRevert("ERC20: transfer amount exceeds balance");
        exploit.attack();

        assertEq(WETH_TOKEN.balanceOf(address(exploit)), 0, "attacker gets no WETH");
        assertEq(HATE.balanceOf(address(exploit)), 0, "attacker keeps no HATE");
        assertEq(WETH_TOKEN.balanceOf(PAIR), pairWethBefore, "pair keeps its WETH");
        assertEq(HATE.balanceOf(PAIR), pairHateBefore, "pair keeps its HATE");
        assertEq(HATE.balanceOf(address(STAKING)), stakingHateBefore, "staking keeps its HATE");
        assertEq(SHATE.circulatingSupply(), circulatingBefore, "no sHATE minted");
        emit log_named_decimal_uint("patched: pair WETH (unchanged)", WETH_TOKEN.balanceOf(PAIR), 18);
        emit log_named_decimal_uint("patched: staking HATE (unchanged)", HATE.balanceOf(address(STAKING)), 9);
    }

    /// Why it reverts: with the patch the stake/unstake round trip returns exactly the
    /// HATE that went in, so the flash loan's 0.3% fee cannot be paid.
    function test_patched_roundTripGainsNothing() public {
        _applyPatch();
        address user = makeAddr("bigStaker");
        uint256 amount = HATE.balanceOf(PAIR) * 9 / 10; // the flash-loan size
        deal(address(HATE), user, amount);

        vm.startPrank(user);
        HATE.approve(address(STAKING), type(uint256).max);
        SHATE.approve(address(STAKING), type(uint256).max);
        for (uint256 i; i < 3; ++i) {
            STAKING.stake(user, HATE.balanceOf(user));
            STAKING.unstake(user, SHATE.balanceOf(user), true);
        }
        vm.stopPrank();

        emit log_named_decimal_uint("patched: HATE in", amount, 9);
        emit log_named_decimal_uint("patched: HATE out after 3 loops", HATE.balanceOf(user), 9);
        assertLe(HATE.balanceOf(user), amount, "stake/unstake loop must not create HATE");
        assertLt(HATE.balanceOf(user), amount * 1000 / 997 + 1, "cannot repay the flash loan");
    }

    /// The patch keeps staking working: one catch-up rebase, then an honest staker
    /// earns the next epoch's reward and can unstake it, and sHATE stays fully backed.
    function test_patched_stakeEarnsRebaseAndUnstakes() public {
        _applyPatch();
        (uint256 length, uint256 number0, uint256 end0,) = STAKING.epoch();
        assertLe(end0, block.timestamp, "epoch is lagging at the fork block");
        emit log_named_uint("epoch length (s)", length);
        emit log_named_uint("epochs behind at the fork block", (block.timestamp - end0) / length + 1);
        emit log_named_decimal_uint("staking HATE", HATE.balanceOf(address(STAKING)), 9);
        emit log_named_decimal_uint("circulating sHATE", SHATE.circulatingSupply(), 9);

        // One rebase catches the epoch up; a second call in the same block does nothing.
        STAKING.rebase();
        (, uint256 number1, uint256 end1, uint256 distribute1) = STAKING.epoch();
        assertEq(number1, number0 + 1, "one rebase");
        assertGt(end1, block.timestamp, "epoch.end is in the future");
        assertLe(end1, block.timestamp + length, "at most one epoch ahead");
        assertEq((end1 - end0) % length, 0, "epoch grid kept");
        STAKING.rebase();
        (, uint256 number2,,) = STAKING.epoch();
        assertEq(number2, number1, "no second rebase in the same epoch");

        // An honest stake: 1:1 sHATE, and the deposit does not change the pending reward.
        address alice = makeAddr("alice");
        uint256 amount = 10_000e9;
        deal(address(HATE), alice, amount);
        vm.startPrank(alice);
        HATE.approve(address(STAKING), amount);
        STAKING.stake(alice, amount);
        vm.stopPrank();
        assertApproxEqAbs(SHATE.balanceOf(alice), amount, 1, "1 HATE -> 1 sHATE");
        (,,, uint256 distributeAfterStake) = STAKING.epoch();
        assertEq(distributeAfterStake, distribute1, "a deposit is not counted as reward");

        // Next epoch: the rebase pays alice her share; she unstakes more than she put in.
        vm.warp(end1);
        STAKING.rebase();
        uint256 sBal = SHATE.balanceOf(alice);
        assertGt(sBal, amount, "rebase reward accrued");
        vm.startPrank(alice);
        SHATE.approve(address(STAKING), sBal);
        STAKING.unstake(alice, sBal, true);
        vm.stopPrank();
        assertEq(HATE.balanceOf(alice), sBal, "unstake pays 1 sHATE -> 1 HATE");
        assertGe(HATE.balanceOf(address(STAKING)), SHATE.circulatingSupply(), "sHATE stays fully backed");
        emit log_named_decimal_uint("patched: alice staked", amount, 9);
        emit log_named_decimal_uint("patched: alice unstaked after one epoch", sBal, 9);
    }
}
