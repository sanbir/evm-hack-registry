// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Bridge.bridgeOut rejects a
// minAmount above _removeDust(originalAmount), as Quantstamp recommends. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/62778-malicious-deposit-with-dust-sensitive-minamount-can-cause-de.sol";

contract PatchPayee {
    receive() external payable {}
}

// Patch verification for finding 62778 (dust-sensitive minAmount wedges batchRelease).
// The control (the queue is frozen on the original code) is the PoC's own test,
// test/62778-malicious-deposit-with-dust-sensitive-minamount-can-cause-de_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62778PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched bridge: Bob's bridgeOut with minAmount 1.0000120 ETH on a
    /// 1.0000123 ETH deposit (dust floor 1.0000100 ETH) is rejected, so the poison entry
    /// never reaches the queue and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Bridge bridge = e.bridge();
        uint256 total = e.ALICE_AMT() + e.BOB_AMT() + e.CAROL_AMT();
        vm.deal(address(this), total);

        vm.expectRevert(bytes("minAmount exceeds dust-adjusted amount"));
        e.run{value: total}();

        // Nothing was queued or locked; no ETH is stuck in the bridge.
        assertEq(bridge.queueLength(), 0, "queue empty");
        assertEq(bridge.head(), 0, "cursor untouched");
        assertEq(address(bridge).balance, 0, "nothing escrowed");
        assertEq(e.stuck().balanceOf(SINK), 0, "nothing locked");
        assertEq(address(this).balance, total, "funds returned with the revert");

        // The same three deposits, with Bob held to the dust-adjusted minimum, all release.
        User alice = e.alice();
        User carol = e.carol();
        alice.deposit{value: 10 ether}(10 ether, 0);
        uint256 bobFloor = e.BOB_AMT() - (e.BOB_AMT() % 1e13);
        PatchPayee bob = new PatchPayee();
        bridge.bridgeOut{value: e.BOB_AMT()}(address(bob), e.BOB_AMT(), bobFloor);
        carol.deposit{value: 10 ether}(10 ether, 0);
        bridge.batchRelease(1);
        bridge.batchRelease(10);
        assertEq(address(alice).balance, 10 ether, "alice paid");
        assertEq(address(bob).balance, bobFloor, "bob paid the dust-adjusted amount");
        assertEq(address(carol).balance, 10 ether, "carol paid");
        assertEq(bridge.head(), 3, "cursor past every deposit");
        console2.log("carol released (wei)");
        console2.log(address(carol).balance);
    }

    /// The patched bridgeOut still accepts every minAmount up to the dust-adjusted amount
    /// (including exactly the floor and 0), rejects anything above it, and batchRelease
    /// pays each deposit its dust-rounded amount.
    function test_patched_bridgeOutAcceptsPayableMinAndReleases() public {
        Bridge bridge = new Bridge();
        PatchPayee a = new PatchPayee();
        PatchPayee b = new PatchPayee();
        uint256 amt = 1_0000123 * 1e11;
        uint256 floor = 1_0000100 * 1e11;

        vm.expectRevert(bytes("minAmount exceeds dust-adjusted amount"));
        bridge.bridgeOut{value: amt}(address(a), amt, floor + 1);
        vm.expectRevert(bytes("minAmount exceeds dust-adjusted amount"));
        bridge.bridgeOut{value: amt}(address(a), amt, amt);

        bridge.bridgeOut{value: amt}(address(a), amt, floor);
        bridge.bridgeOut{value: 10 ether}(address(b), 10 ether, 0);
        assertEq(bridge.queueLength(), 2, "two deposits queued");

        bridge.batchRelease(2);
        assertEq(address(a).balance, floor, "a gets the dust-rounded amount");
        assertEq(address(b).balance, 10 ether, "b gets 10 ETH");
        assertEq(bridge.head(), 2, "cursor advanced");
        assertEq(address(bridge).balance, amt - floor, "only the removed dust stays");
    }
}
