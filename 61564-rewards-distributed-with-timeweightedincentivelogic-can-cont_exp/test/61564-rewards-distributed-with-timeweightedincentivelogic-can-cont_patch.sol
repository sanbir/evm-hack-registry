// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Logic._earnedTimeWeighted
// caps timeDiff at endTimestamp, the change Paladin shipped for TimeWeightedIncentiveLogic.
// Everything else is byte-for-byte the vulnerable file, including the Exploit, LogicFixed,
// and the run it performs.
import "../patch/src/test/61564-rewards-distributed-with-timeweightedincentivelogic-can-cont.sol";

// Patch verification for finding 61564 (time-weighted rewards keep growing after the stream ends).
// The control (the late claim pays extra on the original code) is the PoC's own test,
// test/61564-rewards-distributed-with-timeweightedincentivelogic-can-cont_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61564PatchTest is Test {
    uint256 constant FAIR = 499999173280423147200;
    uint256 constant LATE = 899999834656084416960;
    uint256 constant EXTRA = 400000661375661269760;
    uint256 constant N = 1000 ether;

    /// Same attack, patched Logic: the late claim pays the end-of-window amount,
    /// so the exploit's require(claimed == LATE) reverts and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Logic logic = e.logic();
        Token reward = e.reward();

        vm.expectRevert(bytes("late claim"));
        e.run();

        // The run was rolled back: nothing deposited, nothing paid, extra never kept.
        assertEq(reward.balanceOf(address(logic)), 0, "logic holds no RWD");
        assertEq(reward.balanceOf(address(e)), 0, "staker holds no RWD");
        assertEq(e.claimed(), 0, "claimed rolled back");
        assertEq(e.kept(), 0, "extra not kept");
        assertEq(logic.totalLiquidity(), 0, "stake rolled back");
    }

    /// An honest staker who waits five weeks still receives the end-of-window amount,
    /// and a later claim pays 0. A claim at the end of the week pays the same amount.
    function test_patched_lateClaimPaysEndOfWindowAmount() public {
        Token reward = new Token("Reward", "RWD", 18);
        Logic logic = new Logic(reward);

        logic.stake(100 ether);
        reward.mint(address(this), N);
        reward.approve(address(logic), N);
        logic.depositRewards(N, 1 weeks);

        uint256 snapshot = vm.snapshotState();
        logic.advance(1 weeks);
        uint256 atEnd = logic.claim();
        assertEq(atEnd, FAIR, "claim at the end of the week pays the fair amount");

        require(vm.revertToState(snapshot));
        logic.advance(5 weeks);
        uint256 late = logic.claim();
        assertEq(late, FAIR, "late claim equals the end-of-window amount");
        assertEq(late, atEnd, "waiting past the end does not raise the payout");
        assertTrue(late != LATE, "late claim is not the inflated amount");
        assertEq(late - FAIR, 0, "extra after the end is 0");
        assertEq(reward.balanceOf(address(this)), FAIR, "staker received the fair amount");
        assertEq(reward.balanceOf(address(logic)), N - FAIR, "logic keeps the unpaid remainder");

        logic.advance(1 weeks);
        uint256 second = logic.claim();
        assertEq(second, 0, "a later claim pays 0");
        assertEq(reward.balanceOf(address(this)), FAIR, "second claim pays nothing extra");
    }
}
