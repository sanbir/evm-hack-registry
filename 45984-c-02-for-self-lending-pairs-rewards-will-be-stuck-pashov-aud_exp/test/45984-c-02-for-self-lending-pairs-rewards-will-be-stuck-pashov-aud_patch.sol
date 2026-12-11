// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): when the reward token is not
// lpRewardsToken, AutoCompoundingPodLp._tokenToPairedLpToken now deposits the swapped
// borrow token into the lending pair (via _depositIntoLendingPair) on a self-lending pod,
// the fix Peapods shipped after Pashov C-02. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/45984-c-02-for-self-lending-pairs-rewards-will-be-stuck-pashov-aud.sol";

// Patch verification for finding 45984 (self-lending rewards are never deposited for fTokens).
// The control (the rewards get stuck on the original code) is the PoC's own test,
// test/45984-c-02-for-self-lending-pairs-rewards-will-be-stuck-pashov-aud_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45984PatchTest is Test {
    /// Same run, patched compounder: the 1,000 underlying is deposited for 1,000 fTokens and
    /// compounded into pod LP, so the exploit's check that the underlying is stuck fails and the
    /// whole run is rolled back. Replaying the same harvest afterwards compounds in full.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AutoCompoundingPodLp c = e.compounder();
        assertEq(e.rewardToken().balanceOf(address(c)), 1000 ether, "setup: 1000 reward tokens");

        vm.expectRevert(bytes("underlying stuck in the compounder"));
        e.run();

        // The rolled-back run left nothing stuck.
        assertEq(e.underlying().balanceOf(address(c)), 0, "no underlying stuck");
        assertEq(c.compounded(), 0, "rolled back with the run");

        // The same permissionless harvest on the same state now compounds the rewards.
        c.processRewards(1000 ether);
        assertEq(e.rewardToken().balanceOf(address(c)), 0, "rewards consumed");
        assertEq(e.underlying().balanceOf(address(c)), 0, "no underlying left in the compounder");
        assertEq(e.underlying().balanceOf(address(e.pair())), 1000 ether, "underlying deposited into the pair");
        assertEq(e.fToken().balanceOf(address(c)), 1000 ether, "compounder holds the fTokens");
        assertEq(e.podLp().balanceOf(address(e)), 1000 ether, "staker received 1000 pod LP");
        assertEq(c.compounded(), 1000 ether, "1000 compounded");
        console2.log("patched: pod LP to staker", e.podLp().balanceOf(address(e)));
        console2.log("patched: underlying stuck", e.underlying().balanceOf(address(c)));
    }

    /// The lpRewardsToken branch is unchanged and still compounds; the new branch deposit uses
    /// exactly the swapped amount and leaves no allowance or underlying behind.
    function test_patched_bothRewardBranchesCompound() public {
        ERC20 reward = new ERC20("Reward", "RWD");
        ERC20 lpReward = new ERC20("Pod LP Reward", "pLP");
        ERC20 underlying = new ERC20("Borrow Token", "BORROW");
        ERC20 fToken = new ERC20("Lending Share", "fBORROW");
        ERC20 pod = new ERC20("Pod LP", "POD");
        LendingPair pair = new LendingPair(underlying, fToken);
        Dex dex = new Dex();

        // Reward token == lpRewardsToken: the branch that always deposited.
        AutoCompoundingPodLp same =
            new AutoCompoundingPodLp(lpReward, lpReward, underlying, pair, dex, pod, address(this));
        lpReward.mint(address(same), 400 ether);
        same.processRewards(400 ether);
        assertEq(pod.balanceOf(address(this)), 400 ether, "lpRewardsToken branch compounds");
        assertEq(underlying.balanceOf(address(same)), 0, "nothing stuck (lpRewardsToken branch)");

        // Reward token != lpRewardsToken: the patched branch.
        AutoCompoundingPodLp other =
            new AutoCompoundingPodLp(reward, lpReward, underlying, pair, dex, pod, address(this));
        reward.mint(address(other), 250 ether);
        other.processRewards(250 ether);
        assertEq(fToken.balanceOf(address(other)), 250 ether, "fTokens minted for the swapped amount");
        assertEq(underlying.balanceOf(address(other)), 0, "nothing stuck (other reward branch)");
        assertEq(underlying.allowance(address(other), address(pair)), 0, "allowance fully used");
        assertEq(other.compounded(), 250 ether, "250 compounded");
        assertEq(pod.balanceOf(address(this)), 650 ether, "staker received pod LP from both");
        assertEq(underlying.balanceOf(address(pair)), 650 ether, "pair holds all deposited underlying");
    }
}
