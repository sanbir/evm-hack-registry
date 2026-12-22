// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Bridge.bridgeOut requires
// msg.value == originalAmount before it queues the deposit, as Quantstamp's
// recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import {Bridge, Bob, Exploit} from
    "../patch/src/test/62775-missing-check-of-msgvalue-in-bridgeout-function-allows-dos-o.sol";

// Patch verification for finding 62775 (bridgeOut queues an amount msg.value did not pay).
// The control (the zero-value deposit takes Bob's 10 ETH on the original code) is the
// PoC's own test, test/62775-missing-check-of-msgvalue-in-bridgeout-function-allows-dos-o_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62775PatchTest is Test {
    /// Same run, patched bridge: the zero-value bridgeOut for 10 ETH reverts with "value",
    /// so no debt is queued ahead of Bob and nobody is paid from his deposit.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Bridge bridge = e.bridge();
        Bob bob = e.bob();
        vm.deal(address(this), 10 ether);

        vm.expectRevert(bytes("value"));
        e.run{value: 10 ether}();

        // The run was rolled back: the attacker holds nothing, the 10 ETH is back with the caller.
        assertEq(address(e).balance, 0, "attacker received 0");
        assertEq(address(bridge).balance, 0, "bridge untouched");
        assertEq(address(this).balance, 10 ether, "the 10 ETH never left");

        // The same zero-value call, made directly, is rejected and queues nothing.
        vm.expectRevert(bytes("value"));
        bridge.bridgeOut{value: 0}(10 ether);
        vm.expectRevert();
        bridge.queuedAmount(0);

        // Bob deposits his 10 ETH: he is first in the queue and his release pays him.
        bob.deposit{value: 10 ether}();
        assertEq(bridge.queuedUser(0), address(bob), "bob is index 0");
        bridge.releaseNext();
        assertEq(address(bob).balance, 10 ether, "bob is paid his own 10");
        assertEq(address(bridge).balance, 0, "bridge settled");
        console2.log("bob paid (wei)");
        console2.log(address(bob).balance);
    }

    /// Honest deposits still work: paid deposits of different sizes are queued with their
    /// amounts and released in order, each from its own value.
    function test_patched_paidDepositsQueueAndRelease() public {
        Bridge bridge = new Bridge();
        address alice = makeAddr("alice");
        address carol = makeAddr("carol");
        vm.deal(alice, 3 ether);
        vm.deal(carol, 7 ether);

        vm.prank(alice);
        bridge.bridgeOut{value: 3 ether}(3 ether);
        vm.prank(carol);
        bridge.bridgeOut{value: 7 ether}(7 ether);
        assertEq(bridge.queuedAmount(0), 3 ether, "alice queued 3");
        assertEq(bridge.queuedAmount(1), 7 ether, "carol queued 7");
        assertEq(address(bridge).balance, 10 ether, "bridge holds what was paid");

        // Overpaying or underpaying is rejected too: the amount must equal msg.value.
        address dave = makeAddr("dave");
        vm.deal(dave, 5 ether);
        vm.prank(dave);
        vm.expectRevert(bytes("value"));
        bridge.bridgeOut{value: 5 ether}(4 ether);
        vm.prank(dave);
        vm.expectRevert(bytes("value"));
        bridge.bridgeOut{value: 1 ether}(4 ether);

        bridge.releaseNext();
        bridge.releaseNext();
        assertEq(alice.balance, 3 ether, "alice got her 3 back");
        assertEq(carol.balance, 7 ether, "carol got her 7 back");
        assertEq(dave.balance, 5 ether, "dave's rejected calls kept his 5");
        assertEq(address(bridge).balance, 0, "bridge settled");
    }
}
