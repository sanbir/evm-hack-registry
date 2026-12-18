// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {Bizness, ILocker, Lock} from "./2024-12-Bizness.sol";

// Patch verification for the Bizness Locker reentrancy (Base, Dec 2024).
//
// The fix (patch/fix.diff): splitLock() reduces the source lock and writes the new lock
// BEFORE it calls _feeHandler, whose ETH refund hands control to the caller
// (Checks-Effects-Interactions). The patched runtime in patch/runtime/<address>.hex is the
// patched src/Locker.sol compiled with the on-chain contract's exact settings, immutables
// carried over; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode. The Locker proxy delegatecalls into it.
//
// The attack is the Playground's exploit contract (test/2024-12-Bizness.sol), which mirrors
// test/Bizness_exp.sol: splitLock(11, amount-1) with a 0.001 ETH overpayment, re-entering
// withdrawLock(11) from receive().
//
// Run offline: _shared/run_poc.sh 2024-12-Bizness_exp --match-path test/Bizness_patch.sol -vv

interface IERC20Bal {
    function balanceOf(address) external view returns (uint256);
}

contract BiznessPatchTest is Test {
    address constant LOCKER = 0x80b9C9C883e376c4aA43d72413aB1Bd6A64A0654; // ERC1967 proxy
    address constant LOCKER_IMPL = 0xD6A7Cfa86A41b8f40B8DFeb987582A479EB10693; // vulnerable Locker
    IERC20Bal constant BIZNESS = IERC20Bal(0xF3a605573B93Fd22496f471A88AE45F35C1df5A7);
    address constant ATTACKER = 0x0F30AE8f41a5d3Cc96abd07Adf1550A9A0E557b5; // beneficiary of lock 11
    address constant TREASURY = 0x0977250DbeFE33086Cebfb73970E0473c592fc54; // config.treasury()
    uint256 constant LOCK_ID = 11;
    uint256 constant UNLOCK_TIME = 1735353747; // lock 11's unlockTime, already past at the fork block
    string constant PATCHED_RUNTIME = "patch/runtime/0xd6a7cfa86a41b8f40b8dfeb987582a479eb10693.hex";

    ILocker locker = ILocker(LOCKER);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", 24_282_214 - 1);
        vm.label(LOCKER, "Locker (proxy)");
        vm.label(LOCKER_IMPL, "Locker impl");
        vm.label(address(BIZNESS), "BIZNESS");
    }

    function _applyPatch() internal {
        vm.etch(LOCKER_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's attack: hand lock 11 to the exploit contract (setUp of the PoC), then
    /// splitLock with the overpaid fee. Returns the exploit and lock 11's original amount.
    function _attack() internal returns (Bizness exploit, uint256 amount) {
        exploit = new Bizness();
        vm.deal(address(exploit), 1 ether);
        vm.prank(ATTACKER);
        locker.transferLock(LOCK_ID, address(exploit));
        amount = locker.locks(LOCK_ID).amount;
        exploit.testExploit();
    }

    /// Control: on the original Locker the attacker withdraws all of lock 11 during the
    /// refund AND gets lock 12 for amount-1, so it can take ~2x its position out of the vault.
    function test_vulnerable_reentrantSplitDoubleClaims() public {
        uint256 vaultBefore = BIZNESS.balanceOf(LOCKER);
        (Bizness exploit, uint256 amount) = _attack();
        uint256 inHand = BIZNESS.balanceOf(address(exploit));
        Lock memory split = locker.locks(LOCK_ID + 1);
        emit log_named_decimal_uint("vulnerable: lock 11 amount", amount, 18);
        emit log_named_decimal_uint("vulnerable: BIZNESS in hand after split", inHand, 18);
        emit log_named_decimal_uint("vulnerable: new lock 12 amount", split.amount, 18);
        assertEq(inHand, amount, "full lock 11 withdrawn during the refund");
        assertEq(split.amount, amount - 1, "lock 12 still credits amount-1");

        exploit.withdrawLock(LOCK_ID + 1); // lock 12 is already unlocked
        uint256 taken = vaultBefore - BIZNESS.balanceOf(LOCKER);
        emit log_named_decimal_uint("vulnerable: vault lost", taken, 18);
        assertEq(taken, 2 * amount - 1, "vault pays the position twice");
    }

    /// Patched: the same attack gets 1 wei in hand; lock 12 holds the rest of its own
    /// position, and the vault never pays out more than lock 11 was worth.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 vaultBefore = BIZNESS.balanceOf(LOCKER);
        (Bizness exploit, uint256 amount) = _attack();
        uint256 inHand = BIZNESS.balanceOf(address(exploit));
        Lock memory original = locker.locks(LOCK_ID);
        Lock memory split = locker.locks(LOCK_ID + 1);
        emit log_named_decimal_uint("patched: lock 11 amount before", amount, 18);
        emit log_named_decimal_uint("patched: BIZNESS in hand after split (wei)", inHand, 0);
        emit log_named_decimal_uint("patched: new lock 12 amount", split.amount, 18);
        assertEq(inHand, 1, "re-entrant withdrawLock only gets the 1 wei left in lock 11");
        assertEq(original.amount, 1, "lock 11 was reduced before the refund");
        assertTrue(original.withdrawn, "lock 11 (1 wei) withdrawn");
        assertEq(split.amount, amount - 1, "lock 12 holds the rest");
        assertEq(vaultBefore - BIZNESS.balanceOf(LOCKER), 1, "vault paid out only 1 wei");

        // Even after cashing lock 12, the attacker gets its own position once, not twice.
        exploit.withdrawLock(LOCK_ID + 1);
        uint256 taken = vaultBefore - BIZNESS.balanceOf(LOCKER);
        emit log_named_decimal_uint("patched: vault paid out in total", taken, 18);
        assertEq(BIZNESS.balanceOf(address(exploit)), amount, "attacker ends with exactly its lock");
        assertEq(taken, amount, "other users' deposits untouched");
    }

    /// The patch keeps splitLock working for an honest user: the fee goes to the treasury,
    /// the overpayment is refunded, the amounts split correctly and both locks withdraw.
    function test_patched_splitLockStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        vm.prank(ATTACKER);
        locker.transferLock(LOCK_ID, alice);
        uint256 amount = locker.locks(LOCK_ID).amount;
        uint256 part = amount / 4;

        vm.deal(alice, 1 ether);
        uint256 treasuryBefore = TREASURY.balance;
        vm.prank(alice);
        uint256 splitId = locker.splitLock{value: 0.011 ether}(LOCK_ID, part, UNLOCK_TIME);

        assertEq(splitId, LOCK_ID + 1, "new lock id");
        assertEq(locker.locks(LOCK_ID).amount, amount - part, "source lock reduced");
        assertEq(locker.locks(splitId).amount, part, "split lock created");
        assertEq(locker.locks(splitId).beneficiary, alice, "same beneficiary");
        assertEq(TREASURY.balance - treasuryBefore, 0.01 ether, "fee paid to the treasury");
        assertEq(alice.balance, 1 ether - 0.01 ether, "overpayment refunded");

        vm.startPrank(alice);
        locker.withdrawLock(LOCK_ID);
        locker.withdrawLock(splitId);
        vm.stopPrank();
        assertEq(BIZNESS.balanceOf(alice), amount, "both locks together pay the original amount");
    }
}
