// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BobStaking.stake() forwards
// a new stake to the receiver's DelegationSurrogate when the receiver has already
// delegated, the fix Pashov Audit Group recommended for C-02 (marked Resolved).
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/63718-c-02-stakes-not-forwarded-post-delegation-positions-unwithdr.sol";

// Patch verification for finding 63718 (BOB Staking C-02: stakes not forwarded
// post-delegation, positions unwithdrawable).
// The control (the position freezes on the original code) is the PoC's own test,
// test/63718-c-02-stakes-not-forwarded-post-delegation-positions-unwithdr_exp.sol.
//
// Run offline: forge test --offline -vv
contract StakesNotForwardedPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant DELEGATEE = 0x000000000000000000000000000000000000bEEF;

    uint256 internal constant STAKE1 = 100 ether;
    uint256 internal constant STAKE2 = 50 ether;

    /// Same run, patched BobStaking: the re-stake lands in the surrogate, so unbond()
    /// succeeds and the run's own check that it must revert fails. Then the same
    /// victim sequence step by step: nothing is frozen, the full 150 comes back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("unbond must revert (position frozen)"));
        e.run();
        // The whole run was rolled back: no frozen position was recorded.
        assertEq(e.sinkMarkerBalance(), 0, "no LOCKED-STAKE recorded");
        assertEq(e.frozenAmount(), 0, "nothing frozen");
        assertEq(e.stakingAddr(), address(0), "run rolled back");

        // Same steps as Exploit.run(), by the test contract as the victim.
        (MockERC20 token, BobStaking staking) = _deploy();
        staking.stake(STAKE1, address(this), 0);
        staking.alterGovernanceDelegatee(DELEGATEE);
        staking.stake(STAKE2, address(this), 0);

        address surrogate = address(staking.storedSurrogates(DELEGATEE));
        assertEq(token.balanceOf(surrogate), 150 ether, "surrogate holds the full position");
        assertEq(token.balanceOf(address(staking)), 0, "nothing stranded in BobStaking");
        assertEq(staking.amountStakedOf(address(this)), 150 ether, "accounting 150");

        // The exit path that reverted on the original code now pays out everything.
        staking.instantWithdraw(address(this));
        assertEq(token.balanceOf(address(this)), 150 ether, "victim recovers all 150");
        assertEq(token.balanceOf(surrogate), 0, "surrogate emptied");
        assertEq(staking.amountStakedOf(address(this)), 0, "position closed");
    }

    /// unbond() after a post-delegation re-stake pulls the full 150 back from the
    /// surrogate into BobStaking (the other exit path the finding names).
    function test_patched_unbondAfterReStakePullsFullPosition() public {
        (MockERC20 token, BobStaking staking) = _deploy();
        staking.stake(STAKE1, address(this), 0);
        staking.alterGovernanceDelegatee(DELEGATEE);
        staking.stake(STAKE2, address(this), 0);
        address surrogate = address(staking.storedSurrogates(DELEGATEE));

        staking.unbond();
        assertEq(token.balanceOf(address(staking)), 150 ether, "full position back in BobStaking");
        assertEq(token.balanceOf(surrogate), 0, "surrogate emptied");
        assertEq(staking.amountStakedOf(address(this)), 0, "position unbonded");
    }

    /// Stakes for an undelegated receiver are unchanged (kept in BobStaking); stakes
    /// made FOR a delegated receiver by someone else go to the receiver's surrogate.
    function test_patched_stakeCustodyFollowsReceiverDelegation() public {
        (MockERC20 token, BobStaking staking) = _deploy();
        address alice = address(0xA11CE);

        // Not delegated: no forwarding, tokens stay in BobStaking as before.
        staking.stake(STAKE1, alice, 0);
        assertEq(token.balanceOf(address(staking)), STAKE1, "undelegated stake kept in BobStaking");
        assertEq(staking.amountStakedOf(alice), STAKE1, "alice credited");

        // Alice delegates: her 100 moves to the surrogate.
        vm.prank(alice);
        staking.alterGovernanceDelegatee(DELEGATEE);
        address surrogate = address(staking.storedSurrogates(DELEGATEE));
        assertEq(token.balanceOf(surrogate), STAKE1, "delegated stake in surrogate");

        // A third party stakes 50 for alice: forwarded to alice's surrogate.
        staking.stake(STAKE2, alice, 0);
        assertEq(token.balanceOf(surrogate), 150 ether, "re-stake forwarded to the receiver's surrogate");
        assertEq(token.balanceOf(address(staking)), 0, "nothing stranded");

        // Alice can exit with the full position.
        vm.prank(alice);
        staking.instantWithdraw(alice);
        assertEq(token.balanceOf(alice), 150 ether, "alice withdraws 150");
    }

    function _deploy() internal returns (MockERC20 token, BobStaking staking) {
        token = new MockERC20("BOB Stake", "BOB");
        staking = new BobStaking(address(token));
        token.mint(address(this), STAKE1 + STAKE2);
        token.approve(address(staking), type(uint256).max);
    }
}
