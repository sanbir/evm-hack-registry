// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RToken._update mints each
// account's pending interest into its raw balance and sets its index to the current
// liquidity index before raw units move (_mintUserInterest, as in RAAC's later RToken).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import {Exploit, Usd, LendingPool, RToken, FreshAccount} from
    "../patch/src/test/66155-c-01-users-can-steal-lending-interest-pashov-audit-group-non.sol";

// Patch verification for finding 66155 (Pashov C-01: users can steal lending interest).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66155-c-01-users-can-steal-lending-interest-pashov-audit-group-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66155PatchTest is Test {
    /// Same attack, patched RToken: the moved 100 raw units no longer inherit the
    /// recipient's old index, so the claim is 300, not 400, and run()'s
    /// require(inflated == 400 ether) reverts. Nothing leaves the token contract.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usd usd = e.usd();
        RToken rtoken = e.rtoken();
        assertEq(usd.balanceOf(address(rtoken)), 400 ether, "setup: 200 deposits + 200 reserve");

        vm.expectRevert(bytes("inflated"));
        e.run();

        assertEq(usd.balanceOf(address(rtoken)), 400 ether, "token contract keeps its 400 crvUSD");
        assertEq(usd.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.paid(), 0, "nothing paid");
    }

    /// Same transfer as the attack, done step by step on the patched RToken: the two claims
    /// sum to 300 before and after the move, withdraw pays the fair 300 and leaves the
    /// 100 of reserve the transferred principal never earned.
    function test_patched_transferPreservesFairClaims() public {
        Exploit e = new Exploit();
        Usd usd = e.usd();
        RToken rtoken = e.rtoken();
        FreshAccount fresh = e.fresh();

        uint256 fair = rtoken.balanceOf(address(e)) + rtoken.balanceOf(address(fresh));
        assertEq(fair, 300 ether, "fair claim before");

        vm.prank(address(fresh));
        rtoken.transfer(address(e), 100 ether);

        // 100 raw at index 1e27 accrued 100 of interest into raw; 100 fresh raw added.
        assertEq(rtoken.rawBalanceOf(address(e)), 300 ether, "raw includes accrued interest");
        assertEq(rtoken.balanceOf(address(e)), 300 ether, "claim is the fair 300");
        assertEq(rtoken.balanceOf(address(fresh)), 0, "fresh account emptied");

        uint256 paid = rtoken.withdraw(address(e));
        assertEq(paid, 300 ether, "withdraw pays 300");
        assertEq(usd.balanceOf(address(e)), 300 ether, "receiver gets 300");
        assertEq(usd.balanceOf(address(rtoken)), 100 ether, "100 reserve remains");
    }

    /// Honest lending flow on the patched RToken: deposit, interest accrues with the index,
    /// a transfer between two holders keeps each claim, and both withdraw what they earned.
    function test_patched_depositAccrueTransferWithdraw() public {
        Usd usd = new Usd();
        LendingPool pool = new LendingPool();
        RToken token = new RToken(address(pool), usd);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        usd.mint(address(this), 200 ether);
        usd.approve(address(token), type(uint256).max);
        token.deposit(alice, 100 ether);
        token.deposit(bob, 100 ether);
        pool.setIndex(1.5e27);
        usd.mint(address(token), 100 ether); // interest reserve: 50 for each lender

        assertEq(token.balanceOf(alice), 150 ether, "alice accrued 50");
        assertEq(token.balanceOf(bob), 150 ether, "bob accrued 50");

        vm.prank(alice);
        token.transfer(bob, 50 ether);
        assertEq(token.balanceOf(alice), 100 ether, "alice keeps 150 - 50");
        assertEq(token.balanceOf(bob), 200 ether, "bob has 150 + 50");

        pool.setIndex(2e27);
        usd.mint(address(token), 150 ether); // interest from 1.5e27 to 2e27 on 300 raw
        assertEq(token.balanceOf(alice), 100 ether + 50 ether, "alice accrues on her 100");
        assertEq(token.balanceOf(bob), 200 ether + 100 ether, "bob accrues on his 200");

        assertEq(token.withdraw(alice), 150 ether, "alice withdraws 150");
        assertEq(token.withdraw(bob), 300 ether, "bob withdraws 300");
        assertEq(usd.balanceOf(address(token)), 0, "pool paid exactly what it owed");
    }
}
