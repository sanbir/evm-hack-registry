// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DIAExternalStaking._stake()
// reverts with ZeroPoolSharesMinted() when a stake would mint 0 pool shares, the check
// DIA shipped in lumina-staking commit 95aca80. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/57914-inflation-attack-in-diaexternalstaking-allows-stealing-first.sol";

// Patch verification for finding 57914 (donation inflation attack in DIAExternalStaking).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57914-inflation-attack-in-diaexternalstaking-allows-stealing-first_exp.sol.
//
// Run offline: forge test --offline -vv
contract DIAInflationPatchTest is Test {
    /// Same attack, patched pool: the victim's stake would mint 0 shares, so it reverts and
    /// the whole run() (stake, unstake, donation) is rolled back. Nobody loses anything.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakeToken token = e.token();
        DIAExternalStaking staking = e.staking();
        Victim victim = e.victim();
        assertEq(token.balanceOf(address(victim)), 1000 ether, "setup: victim holds 1000");
        assertEq(token.balanceOf(address(e)), 1001 ether, "setup: attacker holds 1001");

        vm.expectRevert(ZeroPoolSharesMinted.selector);
        e.run();

        // The victim keeps the deposit; the attacker made nothing; the pool is untouched.
        assertEq(token.balanceOf(address(victim)), 1000 ether, "victim keeps 1000");
        assertEq(token.balanceOf(address(e)), 1001 ether, "attacker balance unchanged");
        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(token.balanceOf(address(staking)), 0, "pool holds no tokens");
        assertEq(staking.totalPoolSize(), 0, "pool size 0");
        assertEq(staking.totalShareAmount(), 0, "no shares");
    }

    /// Once the attacker has set up the 1-share / 1000-ether pool, the victim's direct stake
    /// reverts instead of minting 0 shares, and the victim's 1000 stays in their wallet.
    function test_patched_zeroShareStakeRevertsAndVictimKeepsFunds() public {
        StakeToken token = new StakeToken();
        DIAExternalStaking staking = new DIAExternalStaking(token, 1_000_000 ether);
        Victim victim = new Victim();
        token.mint(address(this), 1001 ether);
        token.mint(address(victim), 1000 ether);
        token.approve(address(staking), type(uint256).max);
        uint256 index = staking.stake(1 ether);
        staking.requestUnstake(index);
        staking.unstake(index, 1 ether - 1);
        staking.addRewardToPool(1000 ether);
        assertEq(staking.totalShareAmount(), 1, "attacker left 1 share");
        assertEq(staking.totalPoolSize(), 1000 ether + 1, "pool is 1000 ether + 1 wei");

        vm.expectRevert(ZeroPoolSharesMinted.selector);
        victim.deposit(token, staking, 1000 ether);

        assertEq(token.balanceOf(address(victim)), 1000 ether, "victim keeps 1000");
        assertEq(staking.totalPoolSize(), 1000 ether + 1, "pool size unchanged");
        assertEq(staking.totalShareAmount(), 1, "share supply unchanged");
    }

    /// Honest staking still works: stakes mint proportional shares, rewards accrue to
    /// existing stakers, and unstaking pays out principal plus the earned reward.
    function test_patched_honestStakersEarnAndExit() public {
        StakeToken token = new StakeToken();
        DIAExternalStaking staking = new DIAExternalStaking(token, 1_000_000 ether);
        Victim alice = new Victim();
        Victim bob = new Victim();
        token.mint(address(alice), 100 ether);
        token.mint(address(bob), 150 ether);
        token.mint(address(this), 50 ether);
        token.approve(address(staking), type(uint256).max);

        alice.deposit(token, staking, 100 ether);
        uint256 aliceIndex = staking.stakingIndex();
        assertEq(staking.sharesOf(aliceIndex), 100 ether, "first stake mints 1:1");

        staking.addRewardToPool(50 ether); // pool 150, shares 100
        bob.deposit(token, staking, 150 ether);
        uint256 bobIndex = staking.stakingIndex();
        assertEq(staking.sharesOf(bobIndex), 100 ether, "150 * 100 / 150 = 100 shares");

        staking.requestUnstake(aliceIndex);
        staking.unstake(aliceIndex, 150 ether);
        assertEq(token.balanceOf(address(alice)), 150 ether, "alice gets 100 principal + 50 reward");

        staking.requestUnstake(bobIndex);
        staking.unstake(bobIndex, 150 ether);
        assertEq(token.balanceOf(address(bob)), 150 ether, "bob gets his 150 back");
        assertEq(staking.totalPoolSize(), 0, "pool empty");
        assertEq(staking.totalShareAmount(), 0, "no shares left");
    }
}
