// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool._payout measures the
// buyToken it may spend as balanceOf(pool) - lockedBuy instead of totalRewards, and
// refuses to pay a call unless that unlocked balance covers pnl after the swap.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/57741-h-04-improper-use-of-locked-funds-as-liquidity-in-positionin.sol";

// Patch verification for finding 57741 (Hyperhyper H-04, call payout spends locked funds).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57741-h-04-improper-use-of-locked-funds-as-liquidity-in-positionin_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57741PatchTest is Test {
    uint256 constant N = 1000 ether;

    /// Same attack, patched Pool: the call cannot be paid from the put lock, so the
    /// exploit reverts, and the locker can still withdraw the full 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        Locker locker = e.locker();
        Pool pool = e.pool();

        vm.expectRevert(bytes("payout exceeds unlocked buyToken"));
        e.run();
        assertEq(token.balanceOf(address(e)), 0, "call holder got nothing");

        // The same steps one by one: the put locks 1000, the call exercise for 1000 reverts,
        // and the locker withdraws its whole lock.
        token.mint(address(locker), N);
        locker.deposit(pool, token, N);
        assertEq(pool.lockedBuy(), N, "put locked 1000");

        vm.expectRevert(bytes("payout exceeds unlocked buyToken"));
        pool.exerciseCall(N);
        assertEq(token.balanceOf(address(pool)), N, "lock still in the pool");
        assertEq(token.balanceOf(address(this)), 0, "call holder got nothing");

        assertEq(locker.pull(pool), N, "locker withdrew 1000");
        assertEq(token.balanceOf(address(locker)), N, "locker holds 1000");
        assertEq(pool.lockedBuy(), 0, "lock released");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty after a real withdraw");
    }

    /// A call is still paid from buyToken that is not locked, and the lock stays covered.
    function test_patched_callPaidFromUnlockedBalance() public {
        Asset token = new Asset();
        Locker locker = new Locker();
        Pool pool = new Pool(token);

        token.mint(address(locker), N);
        locker.deposit(pool, token, N);
        token.mint(address(pool), 500 ether); // free buyToken, e.g. bought by an earlier swap

        uint256 paid = pool.exerciseCall(300 ether);
        assertEq(paid, 300 ether, "call paid");
        assertEq(token.balanceOf(address(this)), 300 ether, "call holder received 300");
        assertEq(pool.lastSwap(), 0, "no swap needed: 500 free covers 300");
        assertEq(token.balanceOf(address(pool)), 1200 ether, "pool keeps 1000 locked + 200 free");
        assertEq(pool.lockedBuy(), N, "lock unchanged");

        // The remaining free 200 is the most a further call can take.
        vm.expectRevert(bytes("payout exceeds unlocked buyToken"));
        pool.exerciseCall(201 ether);
        assertEq(pool.exerciseCall(200 ether), 200 ether, "last free 200 paid");
        assertEq(token.balanceOf(address(pool)), N, "exactly the lock is left");
    }

    /// The put locker can withdraw its lock in full when no call has run.
    function test_patched_lockerWithdrawsPut() public {
        Asset token = new Asset();
        Locker locker = new Locker();
        Pool pool = new Pool(token);

        token.mint(address(locker), N);
        locker.deposit(pool, token, N);
        assertEq(locker.pull(pool), N, "locker withdrew 1000");
        assertEq(token.balanceOf(address(locker)), N, "locker holds 1000");
        assertEq(pool.poolAmount(), 0, "pool accounting cleared");
    }
}
