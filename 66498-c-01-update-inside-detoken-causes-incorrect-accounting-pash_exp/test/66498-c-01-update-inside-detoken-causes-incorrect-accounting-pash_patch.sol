// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DEToken._update skips the
// deposit and interest bookkeeping for mint and burn (from or to is address(0)), as the
// audit recommends, and StabilityPool.deposit sets the user's deToken index with
// setUserIndex, as the real StabilityPool._deposit does. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/66498-c-01-update-inside-detoken-causes-incorrect-accounting-pash.sol";

// Patch verification for finding 66498 (Pashov, Regnum Aurum C-01).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66498-c-01-update-inside-detoken-causes-incorrect-accounting-pash_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66498PatchTest is Test {
    uint256 constant RAY = 1e27;

    /// Same attack, patched DEToken: the mint adds no second interest, so the Exploit's own
    /// check that 210 of interest was minted fails and the whole run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RToken rToken = e.rToken();
        DEToken deToken = e.deToken();
        StabilityPool pool = e.pool();

        vm.expectRevert(bytes("interest"));
        e.run();

        // Nothing was paid out and no extra deToken exists.
        assertEq(rToken.balanceOf(address(e)), 0, "exploit got no RToken");
        assertEq(deToken.balanceOf(address(e)), 0, "no deToken minted");
        assertEq(deToken.interestMinted(), 0, "no interest minted inside _update");
        assertEq(rToken.balanceOf(address(pool)), 0, "pool untouched");
    }

    /// The same deposit, made step by step by an honest user on the patched contracts:
    /// the stale 10% index credits the fair 100 interest once, and redemption pays 2,100.
    function test_patched_depositWithInterestRedeemsFair2100() public {
        Exploit e = new Exploit();
        RToken rToken = e.rToken();
        DEToken deToken = e.deToken();
        StabilityPool pool = e.pool();

        rToken.setUserIndex(address(this), 11 * RAY / 10);
        rToken.mint(address(this), 1000 ether);
        rToken.mint(address(pool), 20000 ether);
        rToken.approve(address(pool), type(uint256).max);
        deToken.seed(address(this), 1000 ether, RAY);

        pool.deposit(1000 ether);
        assertEq(deToken.balanceOf(address(this)), 2100 ether, "deToken balance 2100");
        assertEq(deToken.getUserDeposit(address(this)), 2100 ether, "booked deposit 2100");
        assertEq(deToken._scaledTotalSupply(), 2100 ether, "scaled supply tracks the deposit");
        assertEq(deToken.interestMinted(), 0, "no second interest");

        pool.redeem();
        assertEq(rToken.balanceOf(address(this)), 2100 ether, "fair redemption 2100");
        assertEq(rToken.balanceOf(address(pool)), 18900 ether, "pool keeps the 210");
    }

    /// A first deposit (no prior deToken balance) still mints 1:1, sets the user's index, and a
    /// second deposit at the same index adds no interest. Both redeem in full.
    function test_patched_firstDepositStillWorks() public {
        Exploit e = new Exploit();
        RToken rToken = e.rToken();
        DEToken deToken = e.deToken();
        StabilityPool pool = e.pool();

        rToken.setUserIndex(address(this), 11 * RAY / 10);
        rToken.mint(address(this), 800 ether);
        rToken.approve(address(pool), type(uint256).max);

        pool.deposit(500 ether);
        assertEq(deToken.balanceOf(address(this)), 500 ether, "minted 500");
        assertEq(deToken.getUserDeposit(address(this)), 500 ether, "booked 500");
        assertEq(deToken._scaledTotalSupply(), 500 ether, "scaled supply 500");
        assertEq(deToken.getUserIndex(address(this)), 11 * RAY / 10, "index set to the rToken index");

        pool.deposit(300 ether);
        assertEq(deToken.balanceOf(address(this)), 800 ether, "minted 300 more, no interest");
        assertEq(deToken.getUserDeposit(address(this)), 800 ether, "booked 800");
        assertEq(deToken._scaledTotalSupply(), 800 ether, "scaled supply 800");

        pool.redeem();
        assertEq(rToken.balanceOf(address(this)), 800 ether, "redeemed 800");
        assertEq(rToken.balanceOf(address(pool)), 0, "pool settled");
    }

    /// After the deposit that credits the 100 of interest, the user's index is current, so a
    /// repeat deposit at the same rToken index credits no interest again: a second 1,000 adds
    /// exactly 1,000 and three further 1-wei deposits add exactly 3 wei.
    function test_patched_repeatDepositCreditsNoSecondInterest() public {
        Exploit e = new Exploit();
        RToken rToken = e.rToken();
        DEToken deToken = e.deToken();
        StabilityPool pool = e.pool();

        rToken.setUserIndex(address(this), 11 * RAY / 10);
        rToken.mint(address(this), 2000 ether + 3);
        rToken.mint(address(pool), 20000 ether);
        rToken.approve(address(pool), type(uint256).max);
        deToken.seed(address(this), 1000 ether, RAY);

        pool.deposit(1000 ether);
        assertEq(deToken.balanceOf(address(this)), 2100 ether, "first deposit credits 100 once");
        assertEq(deToken.getUserIndex(address(this)), 11 * RAY / 10, "index moved to 1.1e27");

        pool.deposit(1000 ether);
        assertEq(deToken.balanceOf(address(this)), 3100 ether, "second deposit adds 1000, no interest");
        assertEq(deToken.getUserDeposit(address(this)), 3100 ether, "booked 3100");

        pool.deposit(1);
        pool.deposit(1);
        pool.deposit(1);
        uint256 fair = 3100 ether + 3;
        assertEq(deToken.balanceOf(address(this)), fair, "1-wei deposits add 1 wei each");
        assertEq(deToken.getUserDeposit(address(this)), fair, "booked matches balance");
        assertEq(deToken._scaledTotalSupply(), fair, "scaled supply matches");
        assertEq(deToken.interestMinted(), 0, "no interest minted inside _update");

        pool.redeem();
        assertEq(rToken.balanceOf(address(this)), fair, "redeems exactly the fair amount");
        assertEq(rToken.balanceOf(address(pool)), 20000 ether + 2000 ether + 3 - fair, "pool keeps the rest");
    }
}
