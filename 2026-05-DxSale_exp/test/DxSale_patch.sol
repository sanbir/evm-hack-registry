// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the DxSale legacy LP locker drain (May 2026).
//
// The fix (patch/fix.diff): unlockToken() requires block.timestamp > lockedTime instead of
// only checking it in an `if`, and always sets locked = false and lockedAmount = 0 before
// paying out. The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/contracts/DxLock_LP.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code
// the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-05-DxSale_exp --match-path test/DxSale_patch.sol -vv

interface IDxSaleLocker {
    function createLocker(address _lpAddress, uint256 _locktime, uint256 _tokenAmount, string memory _logo)
        external
        payable;
    function unlockToken(uint256 userLockerNumber) external;
    function UserLockerCount(address user) external view returns (uint256);
    function DXLOCKERLP(address user, uint256 n)
        external
        view
        returns (
            bool exists_,
            bool locked_,
            string memory logo,
            uint256 lockedAmount,
            uint256 lockedTime,
            uint256 startTime,
            address lpAddress
        );
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

contract DxSalePatchTest is Test {
    IDxSaleLocker constant LOCKER = IDxSaleLocker(0xEb3a9C56d963b971d320f889bE2fb8B59853e449);
    IERC20Min constant CAKE_LP = IERC20Min(0x88DA6Bc38D5BFEF6e332F87E06a310a9e5f768E2);
    address constant ATTACKER = 0xC4574DDEF299e7E563971e200433e592EeaaFA69;
    uint256 constant FORK_BLOCK = 100_812_089; // same block as test/DxSale_exp.sol
    uint256 constant REPLAY_CALLS = 5; // the real drain tx's 5 onUnlock() events
    string constant PATCHED_RUNTIME = "patch/runtime/0xeb3a9c56d963b971d320f889be2fb8b59853e449.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", FORK_BLOCK);
        vm.label(address(LOCKER), "DxSale_Legacy_Locker");
        vm.label(address(CAKE_LP), "Cake-LP");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(address(LOCKER), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _lock(address user, uint256 n) internal view returns (bool locked_, uint256 amount, uint256 unlockAt) {
        (, locked_,, amount, unlockAt,,) = LOCKER.DXLOCKERLP(user, n);
    }

    /// Control: on the original code the attacker's single 12.87 Cake-LP lock pays out 5 times.
    function test_vulnerable_repeatedUnlockDrainsPool() public {
        (, uint256 lockedAmount,) = _lock(ATTACKER, 0);
        uint256 poolBefore = CAKE_LP.balanceOf(address(LOCKER));

        vm.startPrank(ATTACKER);
        for (uint256 i = 0; i < REPLAY_CALLS; i++) {
            LOCKER.unlockToken(0);
        }
        vm.stopPrank();

        uint256 got = CAKE_LP.balanceOf(ATTACKER);
        emit log_named_decimal_uint("vulnerable: attacker Cake-LP received", got, 18);
        emit log_named_decimal_uint("vulnerable: beyond own deposit", got - lockedAmount, 18);
        assertEq(got, REPLAY_CALLS * lockedAmount, "5x payout of one lock");
        assertEq(poolBefore - CAKE_LP.balanceOf(address(LOCKER)), got, "paid from the shared pool");
    }

    /// The same 5 calls against the patched locker: every call reverts, nothing leaves the pool.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (bool lockedBefore, uint256 amountBefore, uint256 unlockAt) = _lock(ATTACKER, 0);
        uint256 poolBefore = CAKE_LP.balanceOf(address(LOCKER));
        uint256 attackerBefore = CAKE_LP.balanceOf(ATTACKER);
        assertGt(unlockAt, block.timestamp, "the lock has not expired");

        vm.startPrank(ATTACKER);
        for (uint256 i = 0; i < REPLAY_CALLS; i++) {
            vm.expectRevert("err: LockDep - tokens are still locked!");
            LOCKER.unlockToken(0);
        }
        vm.stopPrank();

        emit log_named_decimal_uint("patched: attacker Cake-LP received", CAKE_LP.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: locker Cake-LP", CAKE_LP.balanceOf(address(LOCKER)), 18);
        assertEq(CAKE_LP.balanceOf(ATTACKER), attackerBefore, "attacker receives nothing");
        assertEq(CAKE_LP.balanceOf(address(LOCKER)), poolBefore, "pool keeps every other depositor's LP");
        (bool lockedAfter, uint256 amountAfter,) = _lock(ATTACKER, 0);
        assertEq(lockedAfter, lockedBefore, "lock record untouched");
        assertEq(amountAfter, amountBefore, "lock amount untouched");
    }

    /// After expiry the depositor gets their own deposit back exactly once; the record is closed.
    function test_patched_unlockAfterExpiryPaysOnce() public {
        _applyPatch();
        (, uint256 lockedAmount, uint256 unlockAt) = _lock(ATTACKER, 0);
        uint256 poolBefore = CAKE_LP.balanceOf(address(LOCKER));

        vm.warp(unlockAt + 1);
        vm.prank(ATTACKER);
        LOCKER.unlockToken(0);
        assertEq(CAKE_LP.balanceOf(ATTACKER), lockedAmount, "own deposit returned");
        assertEq(poolBefore - CAKE_LP.balanceOf(address(LOCKER)), lockedAmount, "pool pays exactly one deposit");

        (bool locked_, uint256 amountAfter,) = _lock(ATTACKER, 0);
        assertFalse(locked_, "lock closed");
        assertEq(amountAfter, 0, "lock amount cleared");

        vm.prank(ATTACKER);
        vm.expectRevert("err: LockDep - user's tokens are not locked!");
        LOCKER.unlockToken(0);
        assertEq(CAKE_LP.balanceOf(ATTACKER), lockedAmount, "no second payout");
    }

    /// A new honest lock: create, early unlock refused, unlock after expiry returns the deposit once.
    function test_patched_newLockLifecycle() public {
        _applyPatch();
        vm.store(address(LOCKER), bytes32(uint256(1)), bytes32(uint256(0.01 ether))); // lockFees (slot 1) = deployed default
        address alice = makeAddr("alice");
        uint256 amount = 100 ether;
        deal(address(CAKE_LP), alice, amount);
        vm.deal(alice, 1 ether);

        vm.startPrank(alice);
        CAKE_LP.approve(address(LOCKER), amount);
        LOCKER.createLocker{value: 0.01 ether}(address(CAKE_LP), block.timestamp + 30 days, amount, "");
        assertEq(LOCKER.UserLockerCount(alice), 1);
        assertEq(CAKE_LP.balanceOf(alice), 0, "LP held by the locker");

        vm.expectRevert("err: LockDep - tokens are still locked!");
        LOCKER.unlockToken(0);

        vm.warp(block.timestamp + 30 days + 1);
        LOCKER.unlockToken(0);
        assertEq(CAKE_LP.balanceOf(alice), amount, "deposit returned after expiry");

        vm.expectRevert("err: LockDep - user's tokens are not locked!");
        LOCKER.unlockToken(0);
        vm.stopPrank();
        assertEq(CAKE_LP.balanceOf(alice), amount, "paid once");
    }
}
