// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import {Exploit, ZealToken, ZealPool, ZealVictim} from
    "../patch/src/test/62427-zls1-2-first-depositor-can-front-run-and-steal-the-next-user.sol";

/// Patched ZealPool: the first stake locks DEAD_SHARES (1e9) at 0x...dEaD.
/// The control (attack succeeds on the original code) is
/// test_exploit_rounds_next_stake_to_one_share in the PoC's own test file.
contract Finding62427PatchTest is Test {
    uint256 constant X = 1_000e18;
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;

    /// Same Exploit contract, same run(): the attacker can no longer shrink the
    /// supply to 1 share, so unstake(1e18 - 1) underflows and the whole run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ZealToken token = e.token();
        ZealPool pool = e.pool();
        address victim = address(e.victim());
        assertEq(token.balanceOf(address(e)), 501e18, "attacker seed");
        assertEq(token.balanceOf(victim), X, "victim holds 1000");

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        assertEq(token.balanceOf(address(e)), 501e18, "attacker gains nothing");
        assertEq(token.balanceOf(victim), X, "victim keeps 1000");
        assertEq(pool.shares(victim), 0, "victim never staked");
        assertEq(pool.totalShares(), 0, "pool untouched");
        assertEq(token.balanceOf(address(pool)), 0, "no funds in the pool");
        emit log_named_uint("attacker ZEAL after revert", token.balanceOf(address(e)));
        emit log_named_uint("victim ZEAL after revert", token.balanceOf(victim));
    }

    /// Adapted attack on the patched pool: the attacker unstakes everything it can,
    /// leaving only the 1e9 dead shares, and donates X/2. The victim's stake still
    /// mints ~2e9 shares and keeps almost all its value; the attacker loses the donation.
    function test_patched_inflationAttemptUnprofitable() public {
        ZealToken token = new ZealToken();
        ZealPool pool = new ZealPool(token);
        ZealVictim victim = new ZealVictim(token, pool);
        token.mint(address(this), 1e18 + X / 2);
        token.mint(address(victim), X);
        uint256 attackerStart = token.balanceOf(address(this));

        token.approve(address(pool), type(uint256).max);
        uint256 minted = pool.stake(1e18);
        assertEq(minted, 1e18 - 1e9, "first staker pays for the dead shares");
        pool.unstake(minted);
        assertEq(pool.totalShares(), 1e9, "only dead shares remain");
        pool.addRewards(X / 2);

        victim.deposit(X);
        uint256 victimShares = pool.shares(address(victim));
        uint256 victimValue = (pool.totalStaked() + pool.totalRewards()) * victimShares / pool.totalShares();
        emit log_named_uint("victim shares", victimShares);
        emit log_named_uint("victim redeemable ZEAL", victimValue);
        emit log_named_uint("attacker ZEAL at end", token.balanceOf(address(this)));

        assertGt(victimShares, 1e9, "victim gets real shares, not 1");
        assertGe(victimValue, X - 1e12, "victim loses at most dust");
        assertLt(token.balanceOf(address(this)), attackerStart - 499e18, "attacker loses the donation");
    }

    /// Honest flow: first staker, a reward, a second staker; both unstake their fair share.
    function test_patched_honestStakeAndUnstake() public {
        ZealToken token = new ZealToken();
        ZealPool pool = new ZealPool(token);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        token.mint(alice, 100e18);
        token.mint(bob, 100e18);
        token.mint(address(this), 10e18);

        vm.startPrank(alice);
        token.approve(address(pool), type(uint256).max);
        uint256 aliceShares = pool.stake(100e18);
        vm.stopPrank();
        assertEq(aliceShares, 100e18 - 1e9, "alice minted amount minus dead shares");
        assertEq(pool.shares(DEAD), 1e9, "dead shares locked");
        assertEq(pool.totalShares(), 100e18, "supply equals first stake");

        token.approve(address(pool), type(uint256).max);
        pool.addRewards(10e18); // rate is now 1.1

        vm.startPrank(bob);
        token.approve(address(pool), type(uint256).max);
        uint256 bobShares = pool.stake(100e18);
        uint256 bobOut = pool.unstake(bobShares);
        vm.stopPrank();
        assertApproxEqAbs(bobShares, uint256(100e18) * 10 / 11, 1, "bob priced at 1.1");
        assertApproxEqAbs(bobOut, 100e18, 2, "bob gets his stake back");

        vm.prank(alice);
        uint256 aliceOut = pool.unstake(aliceShares);
        emit log_named_uint("alice out", aliceOut);
        emit log_named_uint("bob out", bobOut);
        // alice owns all but 1e9 of 100e18 shares of a 110e18 pool
        assertApproxEqAbs(aliceOut, uint256(110e18) * (100e18 - 1e9) / 100e18, 2, "alice gets stake + rewards");
        assertEq(pool.totalShares(), 1e9, "only dead shares remain");
    }
}
