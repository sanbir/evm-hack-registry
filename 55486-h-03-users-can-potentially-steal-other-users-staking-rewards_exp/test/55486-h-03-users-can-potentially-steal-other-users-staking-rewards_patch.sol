// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: stake() mints shares of the pre-deposit pool, the formula
// Coinflip shipped in finalizeStake. The Exploit and its run() checks are
// unchanged, including require(bobShare == 480 ether).
import "../patch/src/test/55486-h-03-users-can-potentially-steal-other-users-staking-rewards.sol";

// Patch verification for finding 55486 (later staker takes earlier yield).
// The control is the PoC's own test,
// test/55486-h-03-users-can-potentially-steal-other-users-staking-rewards_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55486PatchTest is Test {
    /// Same run, patched Staking: Bob is credited 200 shares and his claim is
    /// 400, so run() reverts on require(bobShare == 480 ether). The revert
    /// rolls the transfers back: Bob still holds 800 and the pool is empty.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakeToken token = e.token();
        Staking staking = e.staking();
        Staker bob = e.bob();

        assertEq(token.balanceOf(address(bob)), 800 ether, "bob seeded");
        assertEq(token.balanceOf(address(e)), 400 ether, "alice seeded");
        assertEq(token.balanceOf(address(staking)), 0, "pool empty");

        vm.expectRevert(bytes("bob share"));
        e.run();

        assertEq(token.balanceOf(address(bob)), 800 ether, "bob gained nothing");
        assertEq(token.balanceOf(address(e)), 400 ether, "alice still holds 400");
        assertEq(token.balanceOf(address(staking)), 0, "pool rolled back");
        assertEq(e.bobShare(), 0, "no recorded share");
        assertEq(e.aliceLeft(), 0, "no recorded remainder");
        console2.log("patched bob balance");
        console2.log(token.balanceOf(address(bob)));
        console2.log("patched pool");
        console2.log(token.balanceOf(address(staking)));
    }

    /// Honest flow on the patched pool: Alice stakes 100, 100 of yield arrives,
    /// she unstakes 200. A later depositor after the same yield is credited
    /// shares and withdraws only the deposit, leaving Alice's 200 in the pool.
    function test_patched_stakeAndUnstakeStillWork() public {
        StakeToken token = new StakeToken();
        Staking staking = new Staking(token, false);
        Staker alice = new Staker();
        Staker bob = new Staker();
        token.mint(address(alice), 100 ether);
        token.mint(address(bob), 400 ether);
        token.mint(address(this), 100 ether);

        alice.approveAndStake(staking, address(token), 100 ether);
        assertEq(staking.stakedBalances(address(token), address(alice)), 100 ether, "alice shares");
        require(token.transfer(address(staking), 100 ether), "yield");
        assertEq(staking.userShareOf(address(alice), address(token)), 200 ether, "alice claim after yield");

        alice.unstake(staking, address(token), 200 ether);
        assertEq(token.balanceOf(address(alice)), 200 ether, "alice withdrew yield");
        assertEq(token.balanceOf(address(staking)), 0, "pool empty after honest exit");

        // Same start, then a later deposit: Bob gets shares and cannot take Alice's yield.
        StakeToken token2 = new StakeToken();
        Staking staking2 = new Staking(token2, false);
        Staker alice2 = new Staker();
        Staker bob2 = new Staker();
        token2.mint(address(alice2), 100 ether);
        token2.mint(address(bob2), 400 ether);
        token2.mint(address(this), 100 ether);

        alice2.approveAndStake(staking2, address(token2), 100 ether);
        require(token2.transfer(address(staking2), 100 ether), "yield2");
        bob2.approveAndStake(staking2, address(token2), 400 ether);
        uint256 bobShares = staking2.stakedBalances(address(token2), address(bob2));
        assertEq(bobShares, 200 ether, "bob shares");
        uint256 bobShare = staking2.userShareOf(address(bob2), address(token2));
        assertEq(bobShare, 400 ether, "bob claim is the deposit");
        bob2.unstake(staking2, address(token2), bobShare);
        assertEq(token2.balanceOf(address(bob2)), 400 ether, "bob withdrew deposit");
        assertEq(token2.balanceOf(address(staking2)), 200 ether, "alice keeps 200");
        assertEq(staking2.userShareOf(address(alice2), address(token2)), 200 ether, "alice claim intact");
        console2.log("honest alice after yield exit");
        console2.log(token.balanceOf(address(alice)));
        console2.log("later bob shares");
        console2.log(bobShares);
        console2.log("alice remainder");
        console2.log(token2.balanceOf(address(staking2)));
    }
}
