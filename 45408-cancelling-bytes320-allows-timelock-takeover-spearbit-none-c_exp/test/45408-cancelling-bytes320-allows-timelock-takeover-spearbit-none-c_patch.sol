// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): every operation slot in
// Timelock (cancel, propose, execute) is keccak256(id || bytes9(_TIMELOCK_SLOT)), the
// derivation Solady shipped in PR 1231. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import {
    Exploit,
    Timelock,
    MockToken,
    Treasury
} from "../patch/src/test/45408-cancelling-bytes320-allows-timelock-takeover-spearbit-none-c.sol";

// Patch verification for finding 45408 (Solady Timelock: cancel(bytes32(0)) clears the
// min-delay slot). The control (the attack succeeds on the original code) is the PoC's own
// test, test/45408-cancelling-bytes320-allows-timelock-takeover-spearbit-none-c_exp.sol.
//
// Run offline: cd 45408-cancelling-bytes320-allows-timelock-takeover-spearbit-none-c_exp && forge test --offline -vv
contract SoladyTimelockCancelZeroPatchTest is Test {
    bytes4 constant TIMELOCK_INVALID_OPERATION = 0xd639b0bf; // TimelockInvalidOperation(bytes32,uint256)

    /// Same attack, patched Timelock: cancel(bytes32(0)) hashes to an empty slot and reverts,
    /// so the min delay stays, initialize() stays locked and the treasury keeps its 1000 TL.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Timelock tl = e.tl();
        uint256 slotBefore = tl.rawSlot();
        assertEq(slotBefore, ~uint256(1001), "setup: odd delay 1001 stored as bitwise not");

        vm.expectRevert(abi.encodeWithSelector(TIMELOCK_INVALID_OPERATION, bytes32(0), uint256(6)));
        e.run();

        assertEq(tl.rawSlot(), slotBefore, "min-delay slot untouched");
        assertEq(tl.minDelay(), 1001, "min delay still 1001");
        assertFalse(tl.hasRole(address(e), tl.PROPOSER_ROLE()), "attacker is not a proposer");
        assertFalse(tl.hasRole(address(e), tl.EXECUTOR_ROLE()), "attacker is not an executor");
        uint256 taken = e.token().balanceOf(address(e.sink()));
        uint256 left = e.token().balanceOf(address(e.treasury()));
        console.log("tokens taken by attacker sink", taken);
        console.log("tokens left in treasury", left);
        assertEq(taken, 0, "sink got nothing");
        assertEq(left, 1000 ether, "treasury keeps 1000 TL");

        // Without a cleared slot the attacker's re-initialization is still refused.
        address[] memory me = new address[](1);
        me[0] = address(e);
        vm.prank(address(e));
        vm.expectRevert(bytes4(0xc44f149c)); // TimelockAlreadyInitialized()
        tl.initialize(0, address(e), me, me, me);
    }

    /// The patched Timelock still works for honest roles: propose, cancel a real operation,
    /// propose again, and execute after the delay. Cancelling never touches the delay word.
    function test_patched_proposeCancelExecuteStillWork() public {
        MockToken token = new MockToken("TL", "TL", 18);
        Timelock tl = new Timelock();
        Treasury treasury = new Treasury(token, address(tl));
        token.mint(address(treasury), 1000 ether);
        address[] memory me = new address[](1);
        me[0] = address(this);
        tl.initialize(1001, address(this), me, me, me);
        uint256 slotBefore = tl.rawSlot();
        address payee = address(0xBEEF);

        // Delay below the minimum is still refused.
        vm.expectRevert(bytes("delay"));
        tl.propose(address(treasury), payee, 400 ether, 1000);

        bytes32 id = tl.propose(address(treasury), payee, 400 ether, 1001);
        tl.cancel(id);
        assertEq(tl.rawSlot(), slotBefore, "cancelling a real id leaves the min-delay slot");
        assertEq(tl.minDelay(), 1001, "min delay unchanged");

        // A cancelled operation cannot be executed or cancelled twice.
        vm.expectRevert();
        tl.execute(id);
        vm.expectRevert(abi.encodeWithSelector(TIMELOCK_INVALID_OPERATION, id, uint256(6)));
        tl.cancel(id);

        // Re-propose: it is not ready before the delay, then executes once.
        id = tl.propose(address(treasury), payee, 400 ether, 1001);
        vm.expectRevert();
        tl.execute(id);
        vm.warp(block.timestamp + 1001);
        tl.execute(id);
        assertEq(token.balanceOf(payee), 400 ether, "payee paid after the delay");
        assertEq(token.balanceOf(address(treasury)), 600 ether, "treasury debited once");
        vm.expectRevert();
        tl.execute(id); // done bit set: no replay

        // cancel(bytes32(0)) now reverts and initialize() stays locked.
        vm.expectRevert(abi.encodeWithSelector(TIMELOCK_INVALID_OPERATION, bytes32(0), uint256(6)));
        tl.cancel(bytes32(0));
        vm.expectRevert(bytes4(0xc44f149c));
        tl.initialize(0, address(this), me, me, me);
        assertEq(tl.minDelay(), 1001, "min delay still 1001");
    }
}
