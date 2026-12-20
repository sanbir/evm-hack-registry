// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Rewarder._updateReward
// queues empty-window rewards when totalSupply is 0, as Hexens TOKE-4 recommends.
// Everything else is byte-for-byte the vulnerable file, including RewarderFixed
// and the Exploit.
import "../patch/src/test/53522-toke-4-incorrect-updating-of-lastupdateblock-could-result-in.sol";

// Patch verification for finding 53522 (TOKE-4: lastUpdateBlock skips an empty window).
// The control (the empty window strands 500 on the original code) is the PoC's own test,
// test/53522-toke-4-incorrect-updating-of-lastupdateblock-could-result-in_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53522PatchTest is Test {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    uint256 internal constant STAKE = 100 ether;

    /// Same run, patched rewarder: the empty window is queued and paid, so the
    /// rewarder holds 0 and the PoC's check that 500 is stranded reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        Rewarder rewarder = e.rewarder();

        vm.expectRevert(bytes("lost"));
        e.run();

        // The run was rolled back: nobody was paid and nothing is stranded.
        assertEq(token.balanceOf(ALICE), 0, "alice unpaid after revert");
        assertEq(token.balanceOf(BOB), 0, "bob unpaid after revert");
        assertEq(token.balanceOf(address(rewarder)), 0, "rewarder empty after revert");
        assertEq(token.balanceOf(address(e)), 0, "exploit holds nothing");

        // Replay the same sequence without the PoC's stranded-500 check.
        token.mint(address(rewarder), 1_500 ether);
        rewarder.setClock(0);
        rewarder.stake(ALICE, STAKE);
        rewarder.setClock(5);
        rewarder.withdraw(ALICE, STAKE);
        rewarder.setClock(10);
        rewarder.stake(BOB, STAKE);
        assertEq(rewarder.queuedRewards(), 500 ether, "empty window queued");
        rewarder.setClock(15);
        rewarder.getReward(BOB);
        rewarder.getReward(ALICE);
        rewarder.claimQueued(address(this));

        assertEq(token.balanceOf(ALICE), 500 ether, "alice paid");
        assertEq(token.balanceOf(BOB), 500 ether, "bob paid");
        assertEq(token.balanceOf(address(this)), 500 ether, "queued paid");
        assertEq(token.balanceOf(address(rewarder)), 0, "nothing stranded");
        console2.log("patched queued paid", token.balanceOf(address(this)));
        console2.log("patched rewarder left", token.balanceOf(address(rewarder)));
    }

    /// An honest staker still earns the reward rate for the blocks they are staked.
    function test_patched_stakeAndClaimStillPays() public {
        RewardToken token = new RewardToken();
        Rewarder rewarder = new Rewarder(token);
        token.mint(address(rewarder), 1_500 ether);

        rewarder.setClock(0);
        rewarder.stake(ALICE, STAKE);
        rewarder.setClock(5);
        assertEq(rewarder.earned(ALICE), 500 ether, "alice earned");
        rewarder.getReward(ALICE);
        assertEq(token.balanceOf(ALICE), 500 ether, "alice claimed");
        rewarder.withdraw(ALICE, STAKE);
        assertEq(rewarder.totalSupply(), 0, "alice exited");
        assertEq(rewarder.queuedRewards(), 0, "no empty window yet");
    }
}
