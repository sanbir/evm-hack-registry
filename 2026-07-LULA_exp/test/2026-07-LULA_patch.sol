// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LulaReward.claimReward()
// pays the reward in LULA out of the reward contract's own balance and never redeems
// it against the LULA/USDT pair. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import {Exploit, LulaReward, Pair, MiniERC20, IERC20} from "../patch/src/test/2026-07-LULA.sol";

// Patch verification for the LULA reward-payout pool drain (BSC, 2026-07).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/2026-07-LULA_exp.sol (test_exploit_rewardRecycle_drainsPair).
//
// Run (local, no fork): cd 2026-07-LULA_exp && forge test --offline -vv
contract LULAPatchTest is Test {
    uint256 constant POOL = 600000e18;
    uint256 constant REWARD = 22000000e18;

    /// Same attack, patched LulaReward: the 22M LULA credit is not backed by LULA the
    /// reward contract holds, so the claim reverts and the pair keeps all its USDT.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniERC20 usdt = e.usdt();
        Pair pair = e.pair();
        LulaReward reward = e.reward();
        assertEq(usdt.balanceOf(address(pair)), POOL, "setup: pair holds 600K USDT");
        assertEq(reward.rewardLula(address(e)), REWARD, "setup: 22M LULA credit");

        vm.expectRevert(bytes("reward not backed"));
        e.run();

        // The pool is untouched: no USDT left it and its reserves did not move.
        assertEq(usdt.balanceOf(address(pair)), POOL, "pair keeps its 600K USDT");
        assertEq(pair.rUsdt(), POOL, "USDT reserve unchanged");
        assertEq(pair.rLula(), POOL, "LULA reserve unchanged");
        assertEq(usdt.balanceOf(address(e)), 0, "attacker got no USDT");
        assertEq(e.profit(), 0, "no profit recorded");
        // The revert also rolled back the zeroing of the credit.
        assertEq(reward.rewardLula(address(e)), REWARD, "credit rolled back");
        emit log_named_decimal_uint("pair USDT after the blocked attack", usdt.balanceOf(address(pair)), 18);
    }

    /// Honest flow: a reward the contract actually holds is paid out in LULA, the
    /// credit is cleared, and the pair's balances and reserves do not move.
    function test_patched_backedRewardPaidWithoutTouchingPair() public {
        MiniERC20 lula = new MiniERC20("LULA", "LULA");
        MiniERC20 usdt = new MiniERC20("Tether USD", "USDT");
        Pair pair = new Pair(IERC20(address(lula)), IERC20(address(usdt)));
        LulaReward reward = new LulaReward(IERC20(address(lula)), pair);
        pair.seed(POOL, POOL);
        usdt.mint(address(pair), POOL);

        lula.mint(address(reward), 1000e18); // the protocol funds the reward budget
        address alice = makeAddr("alice");
        reward.seedReward(alice, 400e18); // alice has earned 400 LULA of rewards

        vm.prank(alice);
        uint256 paid = reward.claimReward();

        assertEq(paid, 400e18, "claim returns the amount paid");
        assertEq(lula.balanceOf(alice), 400e18, "alice receives her 400 LULA");
        assertEq(lula.balanceOf(address(reward)), 600e18, "budget reduced by 400");
        assertEq(reward.rewardLula(alice), 0, "credit cleared");
        assertEq(usdt.balanceOf(alice), 0, "no USDT taken from the pool");
        assertEq(usdt.balanceOf(address(pair)), POOL, "pair USDT unchanged");
        assertEq(pair.rUsdt(), POOL, "USDT reserve unchanged");
        assertEq(pair.rLula(), POOL, "LULA reserve unchanged");

        // A second claim has nothing left to pay.
        vm.prank(alice);
        assertEq(reward.claimReward(), 0, "nothing left to claim");
        assertEq(lula.balanceOf(alice), 400e18, "no double payout");
    }
}
