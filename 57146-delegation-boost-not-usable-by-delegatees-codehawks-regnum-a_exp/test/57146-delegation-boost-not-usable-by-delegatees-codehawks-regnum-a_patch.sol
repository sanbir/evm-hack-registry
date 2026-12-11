// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BoostController.delegateBoost
// records the delegation as userBoosts[delegatee][delegator] and credits delegatedIn[delegatee];
// _calculateBoost adds delegatedIn[user] to the user's own ve. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57146-delegation-boost-not-usable-by-delegatees-codehawks-regnum-a.sol";

// Patch verification for finding 57146 (a delegated boost is never usable by the delegatee).
// The control (the delegatee is paid 9 wei on the original code) is the PoC's own test,
// test/57146-delegation-boost-not-usable-by-delegatees-codehawks-regnum-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57146PatchTest is Test {
    address internal constant POOL = address(uint160(0xBEEF));
    uint256 internal constant VE_AMOUNT = 1_000_000 ether;
    uint256 internal constant POT = 1000 ether;

    /// Same run, patched controller: the delegation is no longer stored under the delegator,
    /// so the exploit's check that it finds the record at userBoosts[delegator][delegatee]
    /// fails and the run is rolled back before any payout. The same steps then pay the
    /// delegatee its fair half instead of 9 wei.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BoostController boost = e.boost();
        Erc20 reward = e.reward();
        Erc20 ve = e.ve();
        address delegatee = address(e.delegatee());
        address other = address(e.other());

        vm.expectRevert(bytes("delegation record"));
        e.run();

        // Rolled back: no pot, no payout, no delegation.
        assertEq(reward.balanceOf(other), 0, "other not overpaid");
        assertEq(reward.balanceOf(delegatee), 0, "nothing paid");
        assertEq(boost.delegatedIn(delegatee), 0, "no delegation left");

        // The same steps from this contract (the delegator) on the same deployment.
        ve.mint(address(this), VE_AMOUNT);
        ve.mint(other, VE_AMOUNT);
        boost.delegateBoost(delegatee, VE_AMOUNT, 7 days);
        reward.mint(address(boost), POT);
        boost.settle(POOL, delegatee, other);

        (uint256 boostDelegatee,,,) = boost.userBoosts(delegatee, POOL);
        (uint256 boostOther,,,) = boost.userBoosts(other, POOL);
        assertEq(boostDelegatee, VE_AMOUNT, "delegatee boost = delegated ve, not MIN_BOOST");
        assertEq(boostOther, VE_AMOUNT, "other boost = own ve");
        assertEq(reward.balanceOf(delegatee), 500 ether, "delegatee paid half");
        assertEq(reward.balanceOf(other), 500 ether, "other paid half");
        console2.log("delegatee paid (wei)", reward.balanceOf(delegatee));
        console2.log("other paid (wei)", reward.balanceOf(other));
    }

    /// Delegation bookkeeping on the patched controller: the record sits on the delegatee,
    /// a second delegation from the same delegator to the same delegatee is still rejected,
    /// two delegators add up, and users without delegations keep their old boost.
    function test_patched_delegationRecordedOnDelegatee() public {
        Erc20 reward = new Erc20();
        Erc20 ve = new Erc20();
        BoostController boost = new BoostController(ve, reward, POOL);
        address delegatee = address(new Holder());
        address plain = address(new Holder());
        address second = makeAddr("secondDelegator");

        ve.mint(address(this), 300 ether);
        ve.mint(second, 200 ether);
        ve.mint(delegatee, 50 ether);

        boost.delegateBoost(delegatee, 300 ether, 7 days);
        (uint256 amount, uint256 expiry, address to,) = boost.userBoosts(delegatee, address(this));
        assertEq(amount, 300 ether, "record keyed delegatee => delegator");
        assertEq(expiry, block.timestamp + 7 days, "expiry");
        assertEq(to, delegatee, "delegatedTo");
        (uint256 oldSlot,,,) = boost.userBoosts(address(this), delegatee);
        assertEq(oldSlot, 0, "nothing under delegator => delegatee");

        vm.expectRevert(BoostController.BoostAlreadyDelegated.selector);
        boost.delegateBoost(delegatee, 1 ether, 7 days);

        vm.prank(second);
        boost.delegateBoost(delegatee, 200 ether, 30 days);
        assertEq(boost.delegatedIn(delegatee), 500 ether, "two delegations add up");

        boost.updateUserBoost(delegatee, POOL);
        (uint256 b,,,) = boost.userBoosts(delegatee, POOL);
        assertEq(b, 550 ether, "own 50 ve + 500 delegated");

        boost.updateUserBoost(plain, POOL);
        (uint256 p,,,) = boost.userBoosts(plain, POOL);
        assertEq(p, boost.MIN_BOOST(), "no ve, no delegation: MIN_BOOST as before");

        vm.expectRevert(BoostController.PoolNotSupported.selector);
        boost.updateUserBoost(delegatee, delegatee);
    }
}
