// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BoostController.updateUserBoost
// now requires msg.sender == user, the caller check the finding recommends. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, Token, Alice, BoostController} from
    "../patch/src/test/57206-lack-of-access-control-in-boostcontrollerupdateuserboost-lea.sol";

// Patch verification for finding 57206 (no access control in BoostController.updateUserBoost).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57206-lack-of-access-control-in-boostcontrollerupdateuserboost-lea_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57206PatchTest is Test {
    /// Same attack, patched controller: the attacker's updateUserBoost(Alice, attackerPool)
    /// reverts "auth", so Alice's boost is never redirected and she can still delegate.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BoostController controller = e.controller();
        Token reward = e.reward();
        Alice alice = e.alice();
        address poolA = e.POOL_A();

        vm.expectRevert(bytes("auth"));
        e.run();

        // Nothing was written for Alice and the attacker was paid nothing.
        assertEq(controller.delegatedPool(address(alice)), address(0), "alice not redirected");
        assertEq(controller.userBoost(address(e), address(alice)), 0, "no forced boost");
        assertEq(controller.poolBoost(address(e)), 0, "attacker pool total untouched");
        assertEq(reward.balanceOf(address(e)), 0, "attacker got 0");

        // Alice's own delegation still works and the epoch pays the pool she chose.
        alice.delegate(controller, poolA);
        reward.mint(address(controller), 1000 ether);
        controller.payRewards(poolA, address(e));
        assertEq(controller.delegatedPool(address(alice)), poolA, "alice chose pool A");
        assertEq(reward.balanceOf(poolA), 1000 ether, "pool A paid 1000");
        assertEq(reward.balanceOf(address(e)), 0, "attacker pool paid 0");
    }

    /// A user can still refresh her own boost: updateUserBoost from the user herself picks up
    /// a larger ve balance and moves the pool total by the difference.
    function test_patched_userCanRefreshOwnBoost() public {
        Token ve = new Token("veRAAC");
        Token reward = new Token("RAAC");
        BoostController controller = new BoostController(ve, reward);
        address pool = address(uint160(0xA11A));
        address user = address(uint160(0xA1CE));
        controller.support(pool);
        ve.mint(user, 1000 ether);

        vm.prank(user);
        controller.updateUserBoost(user, pool);
        assertEq(controller.userBoost(pool, user), 1000 ether, "boost set");
        assertEq(controller.poolBoost(pool), 1000 ether, "pool total");
        assertEq(controller.delegatedPool(user), pool, "delegated");

        ve.mint(user, 500 ether);
        vm.prank(user);
        controller.updateUserBoost(user, pool);
        assertEq(controller.userBoost(pool, user), 1500 ether, "boost refreshed");
        assertEq(controller.poolBoost(pool), 1500 ether, "pool total refreshed");
    }
}
