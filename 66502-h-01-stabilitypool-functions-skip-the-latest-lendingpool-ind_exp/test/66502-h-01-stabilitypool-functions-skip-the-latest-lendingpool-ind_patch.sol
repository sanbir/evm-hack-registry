// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StabilityPool.deposit calls
// lendingPool.updateState() before it reads getNormalizedIncome(), the fix Pashov Audit
// Group recommended. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import {Exploit, Asset, LendingPool, RToken, StabilityPool, ILendingPool} from
    "../patch/src/test/66502-h-01-stabilitypool-functions-skip-the-latest-lendingpool-ind.sol";

// Patch verification for finding 66502 (StabilityPool.deposit prices with a stale index).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66502-h-01-stabilitypool-functions-skip-the-latest-lendingpool-ind_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66502PatchTest is Test {
    /// Same attack, patched pool: deposit refreshes the index to 1.5 RAY first and pays the
    /// fair 2, so the Exploit's own check that it was paid at the stale 1 RAY index fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        LendingPool lending = e.lending();
        RToken rToken = e.rToken();
        assertEq(lending.cash(), 10 ether, "setup: supplier cash");
        assertEq(lending.pendingInterest(), 5 ether, "setup: pending interest");

        vm.expectRevert(bytes("stale index"));
        e.run();

        // Nothing was overpaid: the depositor received nothing and the suppliers keep 10.
        assertEq(asset.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(lending.cash(), 10 ether, "supplier cash intact");
        assertEq(rToken.balanceOf(address(e)), 3 ether, "rTokens not burned");
    }

    /// The patched deposit, called directly, pays exactly the fair amount at the fresh index:
    /// 3 scaled at 1.5 RAY = 2, and the 5 of pending interest is merged into the pool.
    function test_patched_depositPaysFreshIndex() public {
        Exploit e = new Exploit(); // reuse its setup: cash 10, pending 5, 3 scaled at 1 RAY
        StabilityPool pool = e.pool();
        LendingPool lending = e.lending();
        Asset asset = e.asset();

        // A fresh depositor with the same position as the Exploit.
        address alice = makeAddr("alice");
        e.rToken().mintScaled(alice, 3 ether, 1e27);

        vm.prank(alice);
        pool.deposit(3 ether);

        assertEq(pool.lastIndex(), 1.5e27, "deposit used the refreshed index");
        assertEq(lending.liquidityIndex(), 1.5e27, "index stored");
        assertEq(lending.pendingInterest(), 0, "interest applied");
        assertEq(pool.lastRaw(), 2 ether, "fair raw amount");
        assertEq(asset.balanceOf(alice), 2 ether, "alice received 2");
        assertEq(lending.cash(), 13 ether, "suppliers keep 15 - 2");
        assertEq(e.rToken().balanceOf(alice), 0, "scaled balance burned");
        assertEq(e.rToken().getUserIndex(alice), 1.5e27, "user index moved to the fresh index");
    }

    /// With no pending interest updateState is a no-op and deposit behaves as before: 1:1.
    function test_patched_noInterestDepositUnchanged() public {
        Asset asset = new Asset();
        RToken rToken = new RToken();
        LendingPool lending = new LendingPool(asset);
        StabilityPool pool = new StabilityPool(ILendingPool(address(lending)), rToken);
        lending.seed(10 ether, 0);
        rToken.mintScaled(address(this), 3 ether, 1e27);

        pool.deposit(3 ether);

        assertEq(lending.liquidityIndex(), 1e27, "index unchanged");
        assertEq(pool.lastRaw(), 3 ether, "1:1 at an unchanged index");
        assertEq(asset.balanceOf(address(this)), 3 ether, "depositor received 3");
        assertEq(lending.cash(), 7 ether, "cash 10 - 3");
    }
}
