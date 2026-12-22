// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool.requestWithdraw()
// now requires the caller to hold at least `amount` RToken, as the audit recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and Alice.
import {
    Token,
    LendingPool,
    Alice,
    Exploit
} from "../patch/src/test/66506-h-05-bypassing-withdrawal-timelock-via-pre-requests-and-tran.sol";

// Patch verification for finding 66506 (H-05, withdrawal timelock queued with no balance).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66506-h-05-bypassing-withdrawal-timelock-via-pre-requests-and-tran_exp.sol.
//
// Run offline: forge test -vv
contract Finding66506PatchTest is Test {
    uint256 constant AMOUNT = 1000 ether;

    /// Same attack, patched pool: Bob cannot queue 1000 while holding 0 RToken, so there is
    /// no mature timelock 30 minutes later and Alice's deposit stays in the pool.
    function test_patched_exploitBlocked() public {
        vm.warp(1000);
        Exploit e = new Exploit();
        LendingPool pool = e.pool();
        Token underlying = e.underlying();
        Token rToken = e.rToken();

        vm.expectRevert(bytes("Insufficient balance for withdrawal request"));
        e.queue();

        (uint256 queued, uint64 readyAt, uint64 expireAt) = pool.timelock(address(e));
        assertEq(queued, 0, "nothing queued");
        assertEq(readyAt, 0, "no readyAt");
        assertEq(expireAt, 0, "no expireAt");

        // 30 minutes later the rest of the attack has no timelock to use.
        vm.warp(1000 + 30 minutes + 1);
        vm.expectRevert(bytes("amount"));
        e.complete();

        assertEq(underlying.balanceOf(address(e)), 0, "bob got no crvUSD");
        assertEq(underlying.balanceOf(address(pool)), 0, "complete() rolled back: Alice never deposited");
        assertEq(underlying.balanceOf(address(e.alice())), AMOUNT, "alice keeps her 1000 crvUSD");
        assertEq(rToken.balanceOf(address(e)), 0, "bob holds no RToken");
    }

    /// An honest depositor can still queue and withdraw what she holds once the timelock matures,
    /// and the same-block and immature-timelock protections still apply.
    function test_patched_depositRequestWithdrawStillWorks() public {
        Token underlying = new Token("crvUSD");
        Token rToken = new Token("RToken");
        LendingPool pool = new LendingPool(underlying, rToken);
        address user = makeAddr("user");
        underlying.mint(user, AMOUNT);

        vm.warp(1000);
        vm.startPrank(user);
        underlying.approve(address(pool), type(uint256).max);
        pool.deposit(AMOUNT);
        assertEq(rToken.balanceOf(user), AMOUNT, "RToken minted");

        // Queuing more than the balance is refused; queuing the balance is accepted.
        vm.expectRevert(bytes("Insufficient balance for withdrawal request"));
        pool.requestWithdraw(AMOUNT + 1);
        pool.requestWithdraw(AMOUNT);
        (uint256 queued, uint64 readyAt,) = pool.timelock(user);
        assertEq(queued, AMOUNT, "queued");
        assertEq(readyAt, 1000 + 30 minutes, "readyAt");

        // Same block as the deposit: still refused.
        vm.expectRevert(bytes("CannotWithdrawInSameBlock"));
        pool.withdraw(AMOUNT);

        // Later, but before readyAt: still refused.
        vm.warp(1000 + 10 minutes);
        vm.expectRevert(bytes("timelock"));
        pool.withdraw(AMOUNT);

        // After the timelock: the full amount comes back.
        vm.warp(1000 + 30 minutes + 1);
        pool.withdraw(AMOUNT);
        vm.stopPrank();

        assertEq(underlying.balanceOf(user), AMOUNT, "user withdrew 1000 crvUSD");
        assertEq(rToken.balanceOf(user), 0, "RToken burned");
        assertEq(underlying.balanceOf(address(pool)), 0, "pool paid out");
    }
}
