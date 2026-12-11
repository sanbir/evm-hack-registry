// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BoostController keeps a
// per-delegator `delegatedBoost` total, caps it at the ve balance and adds every new
// delegation to it. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/57145-multiple-delegation-by-double-spending-boosts-and-lack-of-de.sol";

// Patch verification for finding 57145 (the same veRAAC boost delegated to several recipients).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57145-multiple-delegation-by-double-spending-boosts-and-lack-of-de_exp.sol.
//
// Run: forge test --offline -vv
contract Finding57145PatchTest is Test {
    /// Same attack, patched controller: the second delegation of the same 100 veRAAC
    /// reverts, so run() reverts and no reward is paid out.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Reward reward = e.reward();
        BoostController boost = e.boost();
        assertEq(reward.balanceOf(address(boost)), 200 ether, "setup: pot holds 200");
        assertEq(e.ve().balanceOf(address(e)), 100 ether, "setup: 100 veRAAC");

        vm.expectRevert(bytes("InsufficientVeBalance"));
        e.run();

        assertEq(reward.balanceOf(address(boost)), 200 ether, "pot keeps all 200");
        assertEq(reward.balanceOf(address(e)), 0, "delegator got nothing");
        assertEq(boost.totalDelegated(address(e)), 0, "nothing booked");
        assertEq(boost.delegatedBoost(address(e)), 0, "nothing delegated");
        (uint256 second,,) = boost.userBoosts(address(e), e.user3());
        assertEq(second, 0, "no second delegation");
    }

    /// The controller still works: a 100 veRAAC holder can split the balance across two
    /// recipients (60 + 40), cannot delegate a single wei more, and claims exactly 100.
    function test_patched_splitDelegationUpToBalanceStillWorks() public {
        VeToken ve = new VeToken();
        Reward reward = new Reward();
        BoostController boost = new BoostController(ve, reward);
        ve.mint(address(this), 100 ether);
        reward.mint(address(boost), 200 ether);

        boost.delegateBoost(address(0xB2), 60 ether, 7 days);
        boost.delegateBoost(address(0xB3), 40 ether, 7 days);
        (uint256 a, uint256 expiryA, address toA) = boost.userBoosts(address(this), address(0xB2));
        (uint256 b,, address toB) = boost.userBoosts(address(this), address(0xB3));
        assertEq(a, 60 ether, "first delegation");
        assertEq(b, 40 ether, "second delegation");
        assertEq(toA, address(0xB2), "first recipient");
        assertEq(toB, address(0xB3), "second recipient");
        assertEq(expiryA, block.timestamp + 7 days, "expiry");
        assertEq(boost.delegatedBoost(address(this)), 100 ether, "whole balance delegated");

        vm.expectRevert(bytes("InsufficientVeBalance"));
        boost.delegateBoost(address(0xB4), 1, 7 days);

        uint256 paid = boost.claimRewards();
        assertEq(paid, 100 ether, "claim pays the real boost");
        assertEq(reward.balanceOf(address(this)), 100 ether, "delegator holds 100");
        assertEq(reward.balanceOf(address(boost)), 100 ether, "other 100 stays in the pot");

        // Claiming does not free the boost for a second round of delegations.
        vm.expectRevert(bytes("InsufficientVeBalance"));
        boost.delegateBoost(address(0xB5), 100 ether, 7 days);
    }
}
