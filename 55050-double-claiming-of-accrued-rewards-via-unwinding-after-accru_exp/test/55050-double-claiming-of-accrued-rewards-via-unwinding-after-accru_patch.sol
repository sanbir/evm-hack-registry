// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Unwinding.balanceOf
// returns 0 for every epoch at or before fromEpoch. The old bound started at
// fromEpoch - 1, so the call epoch was included. Everything else is the
// vulnerable file, including Exploit.run.
import "../patch/src/test/55050-double-claiming-of-accrued-rewards-via-unwinding-after-accru.sol";

// Patch verification for finding 55050 (Unwinding.balanceOf includes fromEpoch).
// The control (the call epoch is counted on the original code) is the PoC's own
// test, test/55050-double-claiming-of-accrued-rewards-via-unwinding-after-accru_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55050PatchTest is Test {
    /// Same run, patched module: balanceOf(caller, 5) is 0, so the exploit's
    /// require(counted == 100 ether) reverts before the pot is split.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        Unwinding mod = e.mod();
        address bob = e.BOB();

        vm.expectRevert(bytes("counted"));
        e.run();

        assertEq(token.balanceOf(bob), 0, "bob paid nothing");
        assertEq(token.balanceOf(address(e)), 0, "caller paid nothing");
        assertEq(e.extra(), 0, "extra not stored");
        assertEq(e.bobGot(), 0, "bobGot not stored");
        assertEq(e.lockingPaid(), 0, "run rolled back");
        assertEq(mod.balanceOf(address(e), 5), 0, "no position left");

        // The reverted run did not move the pot. The same module still pays a
        // position that started at epoch 1 the full 100, and pays the epoch-5
        // position nothing.
        mod.seed(bob, 1, 100 ether);
        mod.seed(address(e), 5, 100 ether);
        assertEq(mod.balanceOf(address(e), 5), 0, "arrival epoch excluded");
        assertEq(mod.balanceOf(bob, 5), 100 ether, "earlier position counted");
        mod.distribute(bob, address(e), 5, 100 ether);
        assertEq(token.balanceOf(bob), 100 ether, "bob receives 100");
        assertEq(token.balanceOf(address(e)), 0, "caller receives 0");
        console2.log("bob pot", token.balanceOf(bob));
        console2.log("caller pot", token.balanceOf(address(e)));
    }

    /// A position is absent in its fromEpoch and present the next epoch. Two
    /// positions that both started earlier split a later epoch evenly. The
    /// skipArrival flag agrees with the unconditional bound.
    function test_patched_countsFromTheFollowingEpoch() public {
        RewardToken token = new RewardToken();
        Unwinding mod = new Unwinding(token, false);
        address bob = address(0xB0B);
        address carol = address(0xCA401);

        vm.prank(bob);
        mod.startUnwinding(100 ether, 1);
        assertEq(mod.balanceOf(bob, 1), 0, "absent in the start epoch");
        assertEq(mod.balanceOf(bob, 2), 100 ether, "present the next epoch");

        vm.prank(carol);
        mod.startUnwinding(100 ether, 1);
        mod.distribute(bob, carol, 5, 100 ether);
        assertEq(token.balanceOf(bob), 50 ether, "bob half");
        assertEq(token.balanceOf(carol), 50 ether, "carol half");
        console2.log("even bob", token.balanceOf(bob));
        console2.log("even carol", token.balanceOf(carol));

        RewardToken token2 = new RewardToken();
        Unwinding later = new Unwinding(token2, true);
        address dave = address(0xDA7E);
        later.seed(bob, 1, 100 ether);
        vm.prank(dave);
        later.startUnwinding(100 ether, 5);
        assertEq(later.balanceOf(dave, 5), 0, "flag path excludes epoch 5");
        assertEq(later.balanceOf(dave, 6), 100 ether, "included at epoch 6");
        assertEq(later.balanceOf(bob, 6), 100 ether, "earlier position still counted");
        assertEq(later.balanceOf(address(0x1), 6), 0, "unknown user");
        later.distribute(bob, dave, 6, 100 ether);
        assertEq(token2.balanceOf(bob), 50 ether, "epoch 6 split bob");
        assertEq(token2.balanceOf(dave), 50 ether, "epoch 6 split dave");
        console2.log("epoch6 bob", token2.balanceOf(bob));
        console2.log("epoch6 dave", token2.balanceOf(dave));
    }
}
