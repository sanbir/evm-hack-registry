// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {JumpFarmDrain} from "./2023-09-JumpFarm.sol";

// Patch verification for the JumpFarm (Sept 2023) multi-rebase exploit.
//
// The fix (patch/fix.diff): when Staking.rebase() runs while the epoch schedule is
// behind, it moves epoch.end to one epoch length after block.timestamp instead of
// advancing it by a single epoch. An overdue backlog then yields one rebase, not one per
// stake()/unstake() call. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/contracts/Staking.sol) compiled with the on-chain contract's
// exact compiler settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// The attack is the Playground's JumpFarmDrain (test/2023-09-JumpFarm.sol), a copy of
// the inline attack in test/JumpFarm_exp.sol: 15 WETH Balancer flash loan, buy JUMP,
// 40 x stake/unstake(rebase=true), sell JUMP, repay.
//
// Run: _shared/run_poc.sh 2023-09-JumpFarm_exp --match-path test/JumpFarm_patch.sol -vv

interface IJumpStaking {
    function stake(address _to, uint256 _amount) external;
    function unstake(address _to, uint256 _amount, bool _rebase) external;
    function rebase() external;
    function epoch() external view returns (uint256 length, uint256 number, uint256 end, uint256 distribute);
}

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function totalSupply() external view returns (uint256);
}

contract JumpFarmPatchTest is Test {
    IJumpStaking constant STAKING = IJumpStaking(0x05999eB831ae28Ca920cE645A5164fbdB1D74Fe9);
    IToken constant WETH = IToken(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IToken constant JUMP = IToken(0x39d8BCb39DE75218E3C08200D95fde3a479D7a14);
    IToken constant SJUMP = IToken(0xdd28c9d511a77835505d2fBE0c9779ED39733bdE);
    address constant PAIR = 0x20746FdE9Ae1b7BBD3dBaDDaE3c9244A27bD2b06;

    string constant PATCHED_RUNTIME = "patch/runtime/0x05999eb831ae28ca920ce645a5164fbdb1d74fe9.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 18_070_346);
        vm.label(address(STAKING), "Staking");
        vm.label(address(JUMP), "JUMP");
        vm.label(address(SJUMP), "sJUMP");
        vm.label(PAIR, "JUMP/WETH pair");
    }

    function _applyPatch() internal {
        bytes memory code = vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME)));
        vm.etch(address(STAKING), code);
    }

    /// Control: on the original Staking the attack mints ~60 backlogged epochs and the
    /// attacker keeps ~2.406 WETH of the pool's liquidity.
    function test_vulnerable_exploitDrainsPool() public {
        (, uint256 epochBefore,,) = STAKING.epoch();
        uint256 pairWethBefore = WETH.balanceOf(PAIR);
        uint256 supplyBefore = JUMP.totalSupply();

        JumpFarmDrain drain = new JumpFarmDrain();
        drain.run();

        (, uint256 epochAfter,,) = STAKING.epoch();
        uint256 profit = WETH.balanceOf(address(drain));
        emit log_named_uint("vulnerable: rebases fired", epochAfter - epochBefore);
        emit log_named_decimal_uint("vulnerable: JUMP minted", JUMP.totalSupply() - supplyBefore, 9);
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: pool WETH lost", pairWethBefore - WETH.balanceOf(PAIR), 18);
        assertGt(epochAfter - epochBefore, 50, "the backlog is drained in one tx");
        assertGt(profit, 2 ether, "vulnerable Staking pays out ~2.4 WETH");
    }

    /// The patched contract: the same attack gets one catch-up rebase (before it holds
    /// any sJUMP), its JUMP never grows, and repaying the 15 WETH loan reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (, uint256 epochBefore,,) = STAKING.epoch();
        uint256 pairWethBefore = WETH.balanceOf(PAIR);
        uint256 pairJumpBefore = JUMP.balanceOf(PAIR);
        uint256 supplyBefore = JUMP.totalSupply();

        JumpFarmDrain drain = new JumpFarmDrain();
        // WETH9.transfer has a bare require: the repayment reverts with empty data.
        vm.expectRevert(bytes(""));
        drain.run();

        (, uint256 epochAfter,,) = STAKING.epoch();
        assertEq(epochAfter, epochBefore, "whole tx unwound, no rebase kept");
        assertEq(WETH.balanceOf(address(drain)), 0, "attacker keeps nothing");
        assertEq(WETH.balanceOf(PAIR), pairWethBefore, "pool WETH untouched");
        assertEq(JUMP.balanceOf(PAIR), pairJumpBefore, "pool JUMP untouched");
        assertEq(JUMP.totalSupply(), supplyBefore, "no JUMP minted");
    }

    /// Why it reverts: run the same 40-round stake/unstake loop by hand on the patched
    /// contract. Only one rebase fires, before the attacker is staked, so it ends with
    /// exactly the JUMP it started with.
    function test_patched_loopGainsNothing() public {
        _applyPatch();
        address attacker = makeAddr("attacker");
        uint256 start = 277_039_687_340_311; // the JUMP the 15 WETH bought in the real attack
        deal(address(JUMP), attacker, start);
        (, uint256 epochBefore,,) = STAKING.epoch();

        vm.startPrank(attacker);
        JUMP.approve(address(STAKING), type(uint256).max);
        SJUMP.approve(address(STAKING), type(uint256).max);
        for (uint256 i; i < 40; ++i) {
            STAKING.stake(attacker, JUMP.balanceOf(attacker));
            STAKING.unstake(attacker, SJUMP.balanceOf(attacker), true);
        }
        vm.stopPrank();

        (, uint256 epochAfter, uint256 end,) = STAKING.epoch();
        emit log_named_uint("patched: rebases fired in 80 calls", epochAfter - epochBefore);
        emit log_named_decimal_uint("patched: attacker JUMP after loop", JUMP.balanceOf(attacker), 9);
        assertEq(epochAfter - epochBefore, 1, "one catch-up rebase, not ~60");
        assertGt(end, block.timestamp, "schedule is back in the future");
        assertEq(JUMP.balanceOf(attacker), start, "no free JUMP");
    }

    /// The patch keeps staking working: a staker still earns the next epoch's reward
    /// and can redeem it.
    function test_patched_stakingStillPaysRewards() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 1_000e9;
        deal(address(JUMP), alice, amount);

        vm.startPrank(alice);
        JUMP.approve(address(STAKING), type(uint256).max);
        SJUMP.approve(address(STAKING), type(uint256).max);
        STAKING.stake(alice, amount); // first call catches the schedule up
        vm.stopPrank();
        assertEq(SJUMP.balanceOf(alice), amount, "sJUMP minted 1:1");

        (uint256 length, uint256 number, uint256 end, uint256 distribute) = STAKING.epoch();
        assertEq(end, block.timestamp + length, "next epoch ends one length from now");
        assertGt(distribute, 0, "next epoch has a reward queued");
        STAKING.rebase(); // same block: nothing due
        (, uint256 number2,,) = STAKING.epoch();
        assertEq(number2, number, "no second rebase in the same epoch");

        vm.warp(end); // one real epoch later
        STAKING.rebase();
        (, uint256 number3,,) = STAKING.epoch();
        assertEq(number3, number + 1, "the next epoch rebases normally");
        uint256 sBal = SJUMP.balanceOf(alice);
        emit log_named_decimal_uint("patched: alice sJUMP after one epoch", sBal, 9);
        assertGt(sBal, amount, "staker earned the epoch reward");

        vm.prank(alice);
        STAKING.unstake(alice, sBal, false);
        assertEq(JUMP.balanceOf(alice), sBal, "reward redeemed as JUMP");
    }
}
