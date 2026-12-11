// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BaseGauge.updateUserRewards
// also writes userRewardData[token][msg.sender].integral = rd.rewardPerTokenStored after
// crediting the pending amount, as Pashov's C-04 recommendation asks. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/66158-c-04-failure-to-update-user-integral-enables-double-reward-a.sol";

// Patch verification for finding 66158 (BaseGauge.updateUserRewards never advances integral).
// The control (the double payout happens on the original code) is the PoC's own test,
// test/66158-c-04-failure-to-update-user-integral-enables-double-reward-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66158PatchTest is Test {
    /// Same attack, patched gauge: updateUserRewards books the fair 1000 and advances
    /// integral, so claimRewards sees a zero delta and pays 1000, not 2000. The exploit's
    /// own check that it received double reverts, and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        BaseGauge gauge = e.gauge();
        assertEq(token.balanceOf(address(gauge)), 2000 ether, "setup: gauge funded");

        vm.expectRevert(bytes("double"));
        e.run();

        // Rolled back: the gauge keeps its 2000, nothing booked or paid to the staker.
        assertEq(token.balanceOf(address(gauge)), 2000 ether, "gauge keeps its rewards");
        assertEq(token.balanceOf(address(e)), 0, "staker got nothing");
        assertEq(e.received(), 0, "no payout recorded");

        // The same two calls from an identical position pay exactly one accrual.
        gauge.stake(address(this), 1000 ether);
        gauge.updateUserRewards();
        assertEq(gauge.rewards(address(token), address(this)), 1000 ether, "booked once");
        assertEq(gauge.integralOf(address(this)), 1e18, "integral advanced by the helper");
        gauge.claimRewards();
        assertEq(token.balanceOf(address(this)), 1000 ether, "paid 1000, not 2000");
        assertEq(token.balanceOf(address(gauge)), 1000 ether, "1000 left in the gauge");
        console2.log("patched payout for one 1000 accrual (wei)");
        console2.log(token.balanceOf(address(this)));
    }

    /// The patched helper still checkpoints correctly: repeated calls do not double-book,
    /// a claim without the helper pays the same amount, and a later accrual pays only the
    /// increment since the checkpoint.
    function test_patched_checkpointThenClaimPaysEachAccrualOnce() public {
        Token token = new Token();
        BaseGauge gauge = new BaseGauge(token);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        gauge.stake(alice, 1000 ether);
        gauge.stake(bob, 1000 ether);
        gauge.seed(alice, 1e18); // rewardPerTokenStored = 1e18; alice's and bob's integrals are 0
        token.mint(address(gauge), 10_000 ether);

        // Alice checkpoints twice, then claims: 1000 once.
        vm.startPrank(alice);
        gauge.updateUserRewards();
        gauge.updateUserRewards();
        assertEq(gauge.rewards(address(token), alice), 1000 ether, "second helper call adds nothing");
        gauge.claimRewards();
        vm.stopPrank();
        assertEq(token.balanceOf(alice), 1000 ether, "alice: one accrual");

        // Bob never calls the helper: the claim path alone pays the same 1000.
        vm.prank(bob);
        gauge.claimRewards();
        assertEq(token.balanceOf(bob), 1000 ether, "bob: same accrual via claim only");

        // A new accrual: rewardPerTokenStored rises to 3e18 (seed resets only bob's integral).
        gauge.seed(bob, 3e18);
        vm.startPrank(alice);
        gauge.updateUserRewards();
        assertEq(gauge.rewards(address(token), alice), 2000 ether, "alice: only the 2e18 increment");
        gauge.claimRewards();
        vm.stopPrank();
        assertEq(token.balanceOf(alice), 3000 ether, "alice: 1000 + 2000");
        assertEq(gauge.integralOf(alice), 3e18, "alice checkpointed at 3e18");
    }
}
