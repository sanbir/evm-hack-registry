// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DIAExternalStaking.unstake skips
// the principal and beneficiary transfers when their amount is 0 (DIA commit 67dfcff), and
// WDIA no longer reverts on a zero wad (DIA commit 08833b8). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57917-wdia-prohibits-zero-transfers-which-will-block-rewards-distr.sol";

// Patch verification for finding 57917 (a 100 percent principal share cannot unstake because
// the zero beneficiary transfer reverts). The control (the unstake reverts and 1,100 WDIA stays
// in the pool on the original code) is the PoC's own test,
// test/57917-wdia-prohibits-zero-transfers-which-will-block-rewards-distr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57917PatchTest is Test {
    uint256 internal constant PRINCIPAL = 1_000 ether;
    uint256 internal constant REWARD = 100 ether;

    /// Same run, patched code: the beneficiary amount is still 0, but unstake no longer
    /// reverts, so the run's check that it did (`require(unstakeReverted, ...)`) fails.
    /// Replaying the same calls directly shows the 1,100 WDIA now leaves the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        WDIA token = e.token();
        DIAExternalStaking staking = e.staking();

        vm.expectRevert(bytes("zero transfer reverts"));
        e.run();

        // The run was rolled back: nothing is staked, the staker still holds its 1,100.
        assertEq(token.balanceOf(address(staking)), 0, "nothing left in the pool");
        assertEq(token.balanceOf(address(e)), PRINCIPAL + REWARD, "staker keeps its tokens");

        // The same sequence, step by step, against a fresh patched pool.
        WDIA t = new WDIA();
        DIAExternalStaking s = new DIAExternalStaking(t);
        t.mint(address(this), PRINCIPAL + REWARD);
        t.approve(address(s), type(uint256).max);
        uint256 index = s.stake(PRINCIPAL, 10_000);
        s.addRewardToPool(REWARD);
        s.requestUnstake(index, PRINCIPAL + REWARD);
        assertEq(s.rewardOwed(index), 0, "beneficiary amount is still 0");

        s.unstake(index);
        assertEq(t.balanceOf(address(this)), PRINCIPAL + REWARD, "principal 1000 + reward 100 paid out");
        assertEq(t.balanceOf(address(s)), 0, "pool empty, nothing locked");
        console2.log("patched unstake paid out (wei)", t.balanceOf(address(this)));

        // The request is consumed: a second unstake has nothing to act on.
        vm.expectRevert(bytes("no request"));
        s.unstake(index);
    }

    /// A split share still pays both the principal wallet and the beneficiary, and a
    /// zero-amount WDIA transfer is now a no-op that moves nothing.
    function test_patched_splitShareAndZeroTransfer() public {
        WDIA t = new WDIA();
        DIAExternalStaking s = new DIAExternalStaking(t);
        address staker = address(0xBEEF);
        address funder = address(0xF00D);
        t.mint(staker, PRINCIPAL);
        t.mint(funder, REWARD);
        vm.prank(staker);
        t.approve(address(s), type(uint256).max);
        vm.prank(funder);
        t.approve(address(s), type(uint256).max);

        vm.prank(staker);
        uint256 index = s.stake(PRINCIPAL, 4_000); // 40 percent of rewards to the principal wallet
        vm.prank(funder);
        s.addRewardToPool(REWARD);

        vm.prank(staker);
        s.requestUnstake(index, PRINCIPAL + REWARD);
        assertEq(s.rewardOwed(index), 60 ether, "beneficiary gets 60 of the 100 reward");

        vm.prank(staker);
        s.unstake(index);
        // principalPayoutWallet == beneficiary == staker in this model: 1000 + 40 + 60.
        assertEq(t.balanceOf(staker), PRINCIPAL + REWARD, "staker receives all three legs");
        assertEq(t.balanceOf(address(s)), 0, "pool empty");

        // Zero transfers succeed and change no balance.
        uint256 before = t.balanceOf(staker);
        vm.prank(staker);
        assertTrue(t.transfer(funder, 0), "zero transfer returns true");
        assertEq(t.balanceOf(staker), before, "sender unchanged");
        assertEq(t.balanceOf(funder), 0, "receiver unchanged");

        // Non-zero transfers still check the balance.
        vm.prank(funder);
        vm.expectRevert();
        t.transfer(staker, 1);
    }
}
