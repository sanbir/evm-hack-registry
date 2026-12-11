// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BaseGauge._calculatePendingRewards
// returns only the newly accrued share, as the Pashov Audit Group recommendation asks
// ("return only the delta"). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/66159-c-05-double-counting-stored-rewards-causes-reward-inflation.sol";

// Patch verification for finding 66159 (C-05, stored rewards double-counted in updateUserRewards).
// The control (the pool is drained on the original code) is the PoC's own test,
// test/66159-c-05-double-counting-stored-rewards-causes-reward-inflation_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66159PatchTest is Test {
    address internal constant VICTIM = address(uint160(0xBEEF));

    /// Same run, patched gauge: the second updateUserRewards adds nothing, so the booked
    /// balance stays at the fair 100 and the exploit's check that it doubled to 200 fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        BaseGauge gauge = e.gauge();
        assertEq(token.balanceOf(address(gauge)), 200 ether, "setup: pool holds both shares");

        vm.expectRevert(bytes("twice"));
        e.run();

        // The run was rolled back: nothing paid out, the pool still covers both stakers.
        assertEq(token.balanceOf(address(gauge)), 200 ether, "pool intact");
        assertEq(token.balanceOf(address(e)), 0, "staker received nothing");
        assertEq(e.received(), 0, "no claim recorded");
        assertEq(gauge.rewards(address(token), VICTIM), 100 ether, "victim still booked");

        // The same three updates from the same seeded state book the accrual once.
        vm.startPrank(address(e));
        gauge.updateUserRewards();
        gauge.updateUserRewards();
        gauge.updateUserRewards();
        assertEq(gauge.rewards(address(token), address(e)), 100 ether, "booked once");
        gauge.claimRewards();
        vm.stopPrank();
        assertEq(token.balanceOf(address(e)), 100 ether, "fair 100 paid");
        assertEq(token.balanceOf(address(gauge)), 100 ether, "victim's 100 stays in the pool");
        console2.log("patched: staker paid", token.balanceOf(address(e)));
        console2.log("patched: pool left", token.balanceOf(address(gauge)));
    }

    /// The patched gauge still accrues: repeated updates are idempotent, a later index
    /// increase adds exactly the new share on top of the stored balance, and both
    /// stakers can claim what they are owed.
    function test_patched_rewardsAccrueOnceAndBothStakersClaim() public {
        Token token = new Token();
        BaseGauge gauge = new BaseGauge(token);
        gauge.seed(address(this), 100 ether, 1e18, 0, 0);
        gauge.seed(VICTIM, 100 ether, 1e18, 100 ether, 1e18);
        token.mint(address(gauge), 250 ether);

        gauge.updateUserRewards();
        assertEq(gauge.rewards(address(token), address(this)), 100 ether, "first accrual");
        assertEq(gauge.userRewardPerTokenPaid(address(token), address(this)), 1e18, "checkpointed");
        gauge.updateUserRewards();
        assertEq(gauge.rewards(address(token), address(this)), 100 ether, "no new accrual, no change");

        // The index moves from 1e18 to 1.5e18: 100 staked earn 50 more, added to the stored 100.
        gauge.seed(address(this), 100 ether, 1.5e18, 100 ether, 1e18);
        gauge.updateUserRewards();
        assertEq(gauge.rewards(address(token), address(this)), 150 ether, "stored 100 + new 50");
        assertEq(gauge.userRewardPerTokenPaid(address(token), address(this)), 1.5e18, "checkpointed again");
        gauge.updateUserRewards();
        assertEq(gauge.rewards(address(token), address(this)), 150 ether, "idempotent");

        gauge.claimRewards();
        assertEq(token.balanceOf(address(this)), 150 ether, "staker paid its accrual");
        assertEq(gauge.rewards(address(token), address(this)), 0, "cleared");

        vm.prank(VICTIM);
        gauge.claimRewards();
        assertEq(token.balanceOf(VICTIM), 100 ether, "victim paid its 100");
        assertEq(token.balanceOf(address(gauge)), 0, "every token went to its owner");
    }
}
