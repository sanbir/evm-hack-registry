// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingKo.deligateStake() reads the
// aSugar accrued since lastPrintedAt and mints it to the staker together with the new stake's
// aSugar before the stamp moves (Shieldify H-03 recommendation). Everything else is the
// vulnerable file unchanged, including the Exploit and the run it performs.
import "../patch/src/test/49515-h-03-stakers-can-lose-their-earned-asugar-shieldify-none-ber.sol";

// Patch verification for finding 49515 (Beraji KO: a second stake wipes unclaimed aSugar).
// The control (the bug on the original code) is the PoC's own test,
// test/49515-h-03-stakers-can-lose-their-earned-asugar-shieldify-none-ber_exp.sol.
//
// Run offline: forge test --offline -vv
contract ASugarWipePatchTest is Test {
    uint256 internal constant T0 = 1_700_000_000;
    uint256 internal constant STAKE = 100 ether;
    uint256 internal constant LOST = 1000 ether;
    address internal constant FORFEIT = 0x0000000000000000000000000000000000000B0b;

    /// Same run, patched StakingKo: the second stake pays the 1000 accrued aSugar to the staker,
    /// so nothing is wiped and the run's check that 1000 was wiped reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Sugar sugar = e.sugar();
        StakingKo staking = e.staking();

        vm.expectRevert(bytes("wiped aSugar was not 1000"));
        e.run();

        // The run is rolled back: nothing went to the forfeit record.
        assertEq(sugar.balanceOf(FORFEIT), 0, "forfeit got nothing");
        assertEq(staking.wiped(), 0, "nothing wiped");

        // Replay the run's steps on the same patched StakingKo, one call at a time,
        // to show where the 1000 goes: to the staker.
        StakeToken token = e.stakeToken();
        address staker = address(e);
        vm.startPrank(staker);
        staking.setClock(T0);
        token.approve(address(staking), STAKE * 2);
        staking.open(staker, STAKE);
        staking.setClock(T0 + 10 days);
        assertEq(staking.pending(staker), LOST, "1000 pending before the second stake");
        staking.deligateStake(staker, STAKE);
        uint256 claimed = staking.fullyClaim(staker);
        vm.stopPrank();

        assertEq(sugar.balanceOf(staker), LOST, "staker received the 1000 accrued aSugar");
        assertEq(claimed, 0, "the window was already paid, claim pays nothing extra");
        assertEq(staking.wiped(), 0, "nothing wiped");
        assertEq(sugar.balanceOf(FORFEIT), 0, "forfeit got nothing");
        assertEq(staking.staked(staker), STAKE * 2, "both stakes recorded");
        assertEq(staking.lastPrintedAt(staker), T0 + 10 days, "stamp moved after paying the window");
    }

    /// Honest staker on the patched contract: the second stake pays the first window, accrual then
    /// continues on the combined balance and fullyClaim pays the second window, so the total equals
    /// the token-days staked (100 x 10 days + 200 x 5 days = 2000).
    function test_patched_restakeThenClaimPaysEveryWindow() public {
        Sugar sugar = new Sugar();
        StakeToken token = new StakeToken();
        StakingKo staking = new StakingKo(address(token), address(sugar), FORFEIT);
        address alice = makeAddr("alice");
        token.mint(alice, STAKE * 2);

        vm.startPrank(alice);
        token.approve(address(staking), STAKE * 2);
        staking.setClock(T0);
        staking.open(alice, STAKE);
        staking.setClock(T0 + 10 days);
        staking.deligateStake(alice, STAKE);
        assertEq(sugar.balanceOf(alice), 1000 ether, "first window paid on the second stake");
        assertEq(staking.pending(alice), 0, "nothing left pending right after");

        staking.setClock(T0 + 15 days);
        assertEq(staking.pending(alice), 1000 ether, "200 staked x 5 days pending");
        uint256 paid = staking.fullyClaim(alice);
        vm.stopPrank();

        assertEq(paid, 1000 ether, "claim pays the second window");
        assertEq(sugar.balanceOf(alice), 2000 ether, "every token-day paid once");
        assertEq(token.balanceOf(address(staking)), STAKE * 2, "both stakes pulled");
        assertEq(staking.wiped(), 0, "nothing wiped");
        assertEq(sugar.balanceOf(FORFEIT), 0, "forfeit got nothing");
    }

    /// A second stake with no time elapsed mints nothing extra (no double pay).
    function test_patched_sameClockRestakeMintsNothing() public {
        Sugar sugar = new Sugar();
        StakeToken token = new StakeToken();
        StakingKo staking = new StakingKo(address(token), address(sugar), FORFEIT);
        address bob = makeAddr("bob");
        token.mint(bob, STAKE * 2);

        vm.startPrank(bob);
        token.approve(address(staking), STAKE * 2);
        staking.setClock(T0);
        staking.open(bob, STAKE);
        staking.deligateStake(bob, STAKE);
        vm.stopPrank();

        assertEq(sugar.balanceOf(bob), 0, "no accrual, nothing minted");
        assertEq(staking.staked(bob), STAKE * 2, "both stakes recorded");
    }
}
