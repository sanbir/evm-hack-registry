// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Bribe.withdraw() also
// decrements totalVoting, symmetric with deposit()'s increment, as the finding
// recommends. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/38190-stucked-yield-tokens-upon-withdrawal-of-votes-from-bribe-con.sol";

// Patch verification for finding 38190 (Alchemix Bribe.withdraw() never decrements totalVoting).
// The control (20% of the reward is stuck on the original code) is the PoC's own test,
// test/38190-stucked-yield-tokens-upon-withdrawal-of-votes-from-bribe-con_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38190PatchTest is Test {
    address internal constant ALICE_OWNER = address(0x1001);
    address internal constant BOB_OWNER = address(0x1002);
    address internal constant CAROL_OWNER = address(0x1003);
    address internal constant DAN_OWNER = address(0x1004);
    address internal constant EVE_OWNER = address(0x1005);

    /// Same run, patched Bribe: Bob's withdrawal shrinks totalVoting to 80, so the run's
    /// check that totalVoting stayed at 100 fails and the whole run is rolled back.
    /// Then the same five-voter scenario on a patched Bribe distributes the full reward.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Bribe bribe = e.bribe();
        MockRewardToken rt = e.rewardToken();

        vm.expectRevert(bytes("VULN observed: totalVoting did not shrink after withdraw"));
        e.run();

        // Rolled back: no reward was locked in the Bribe contract.
        assertEq(rt.balanceOf(address(bribe)), 0, "nothing stuck in the Bribe");
        assertEq(rt.balanceOf(address(e)), e.REWARD_AMOUNT(), "reward still with its funder");

        // The same scenario (5 x 20 votes, Bob withdraws, 100 reward, 4 claims) on a
        // patched Bribe this test controls as the voter: nothing is stuck.
        (Bribe b, MockRewardToken t) = _fiveVotersBobWithdraws();
        assertEq(b.totalVoting(), 80e18, "totalVoting follows the withdrawal");

        t.mint(address(this), 100e18);
        b.notifyRewardAmount(100e18);
        b.getRewardForOwner(1);
        b.getRewardForOwner(3);
        b.getRewardForOwner(4);
        b.getRewardForOwner(5);

        assertEq(t.balanceOf(ALICE_OWNER), 25e18, "Alice gets 20/80 of the reward");
        assertEq(t.balanceOf(CAROL_OWNER), 25e18, "Carol gets 20/80");
        assertEq(t.balanceOf(DAN_OWNER), 25e18, "Dan gets 20/80");
        assertEq(t.balanceOf(EVE_OWNER), 25e18, "Eve gets 20/80");
        assertEq(t.balanceOf(address(b)), 0, "no reward stuck in the Bribe");
        console2.log("patched: stuck in Bribe", t.balanceOf(address(b)));
        console2.log("patched: paid to each remaining voter", t.balanceOf(ALICE_OWNER));
    }

    /// deposit/withdraw keep totalVoting equal to the sum of live balances, a partial
    /// withdrawal is counted exactly, and a voter who withdrew everything has no claim.
    function test_patched_depositWithdrawKeepTotalsInSync() public {
        MockRewardToken t = new MockRewardToken();
        Bribe b = new Bribe(address(this), address(t));
        b.setOwner(1, ALICE_OWNER);
        b.setOwner(2, BOB_OWNER);

        b.deposit(60e18, 1);
        b.deposit(40e18, 2);
        assertEq(b.totalVoting(), 100e18, "deposits add up");

        b.withdraw(20e18, 1); // partial
        assertEq(b.balanceOf(1), 40e18, "Alice keeps 40");
        assertEq(b.totalSupply(), 80e18, "totalSupply 80");
        assertEq(b.totalVoting(), 80e18, "totalVoting 80, equal to totalSupply");

        b.deposit(20e18, 2);
        assertEq(b.totalVoting(), 100e18, "re-deposit counted again");

        b.withdraw(60e18, 2); // Bob leaves completely
        assertEq(b.totalVoting(), 40e18, "only Alice's 40 remain");

        t.mint(address(this), 10e18);
        b.notifyRewardAmount(10e18);
        b.getRewardForOwner(1);
        assertEq(t.balanceOf(ALICE_OWNER), 10e18, "sole remaining voter gets the whole reward");
        assertEq(t.balanceOf(address(b)), 0, "nothing left behind");

        vm.expectRevert(bytes("no rewards to claim"));
        b.getRewardForOwner(2);

        // Withdrawing more than was voted still underflows (checked arithmetic), as before.
        vm.expectRevert();
        b.withdraw(1, 2);
    }

    function _fiveVotersBobWithdraws() internal returns (Bribe b, MockRewardToken t) {
        t = new MockRewardToken();
        b = new Bribe(address(this), address(t));
        b.setOwner(1, ALICE_OWNER);
        b.setOwner(2, BOB_OWNER);
        b.setOwner(3, CAROL_OWNER);
        b.setOwner(4, DAN_OWNER);
        b.setOwner(5, EVE_OWNER);
        for (uint256 id = 1; id <= 5; id++) {
            b.deposit(20e18, id);
        }
        assertEq(b.totalVoting(), 100e18, "setup: 5 x 20 votes");
        b.withdraw(20e18, 2); // Bob
    }
}
