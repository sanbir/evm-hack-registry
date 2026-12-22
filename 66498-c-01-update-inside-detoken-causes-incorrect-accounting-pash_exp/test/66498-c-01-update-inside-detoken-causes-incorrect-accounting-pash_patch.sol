// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DEToken._update skips the
// deposit and interest bookkeeping for mint and burn (from or to is address(0)), as the
// audit recommends. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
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

    /// A first deposit (no prior deToken balance) still mints 1:1 and redeems in full.
    function test_patched_firstDepositStillWorks() public {
        Exploit e = new Exploit();
        RToken rToken = e.rToken();
        DEToken deToken = e.deToken();
        StabilityPool pool = e.pool();

        rToken.setUserIndex(address(this), 11 * RAY / 10);
        rToken.mint(address(this), 500 ether);
        rToken.approve(address(pool), type(uint256).max);

        pool.deposit(500 ether);
        assertEq(deToken.balanceOf(address(this)), 500 ether, "minted 500");
        assertEq(deToken.getUserDeposit(address(this)), 500 ether, "booked 500");
        assertEq(deToken._scaledTotalSupply(), 500 ether, "scaled supply 500");

        pool.redeem();
        assertEq(rToken.balanceOf(address(this)), 500 ether, "redeemed 500");
        assertEq(rToken.balanceOf(address(pool)), 0, "pool settled");
    }
}
