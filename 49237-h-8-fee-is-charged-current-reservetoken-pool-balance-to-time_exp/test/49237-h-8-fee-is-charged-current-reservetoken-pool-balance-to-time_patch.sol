// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool.create settles the fee owed on
// the current balance (_accrueFees) before it pulls the deposit, as the Sherlock finding
// recommends (claim fees inside create/redeem). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/49237-h-8-fee-is-charged-current-reservetoken-pool-balance-to-time.sol";

// Patch verification for finding 49237 (Plaza Pool: a year of fees charged on the balance after
// a deposit). The control (the overcharge on the original code) is the PoC's own test,
// test/49237-h-8-fee-is-charged-current-reservetoken-pool-balance-to-time_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49237PatchTest is Test {
    function setUp() public {
        vm.warp(1706591104);
    }

    /// Same run, patched pool: the deposit first settles the 0.10 owed on the 10 token year,
    /// so the beneficiary's claim right after the deposit finds nothing to take and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Pool pool = e.pool();
        Token token = e.reserveToken();
        Lp lp = e.lp();

        vm.expectRevert(bytes("NoFeesToClaim"));
        e.run();

        // Nothing was overcharged: the run was rolled back.
        assertEq(token.balanceOf(address(e)), 0, "beneficiary took nothing");
        assertEq(token.balanceOf(address(lp)), 1000 ether, "LP keeps its 1000");
        assertEq(token.balanceOf(address(pool)), 10 ether, "pool keeps its 10");

        // The same steps, one by one: the fee the year earns is 0.10, never 10.10.
        pool.arm(365 days);
        lp.create(pool, 1000 ether);
        assertEq(token.balanceOf(address(e)), 0.1 ether, "deposit settled the fair 0.10");
        assertEq(token.balanceOf(address(pool)), 1009.9 ether, "pool: 10 - 0.10 + 1000");
        assertEq(pool.getFeeAmount(), 0, "the fresh deposit owes nothing yet");
        assertEq(pool.lastFeeClaimTime(), block.timestamp, "clock restarted at the deposit");
        console2.log("fee paid for the 10 token year (wei)", token.balanceOf(address(e)));
    }

    /// The patched pool still charges the full rate: the deposit pays its own share from the
    /// moment it arrives, and the beneficiary can claim it as before.
    function test_patched_feesAccrueOnEachBalance() public {
        Exploit e = new Exploit();
        Pool pool = e.pool();
        Token token = e.reserveToken();
        Lp lp = e.lp();

        // Year 1: 10 tokens. The deposit at the end settles 1% of 10.
        pool.arm(365 days);
        lp.create(pool, 1000 ether);
        assertEq(token.balanceOf(address(e)), 0.1 ether, "year 1 fee on 10");

        // Year 2: 1009.9 tokens for the whole year. The beneficiary claims 1% of that.
        vm.warp(block.timestamp + 365 days);
        assertEq(pool.getFeeAmount(), 10.099 ether, "year 2 fee on 1009.9");
        vm.prank(address(e));
        pool.claimFees();
        assertEq(token.balanceOf(address(e)), 0.1 ether + 10.099 ether, "both years paid");
        assertEq(pool.getFeeAmount(), 0, "nothing left to claim");

        // claimFees keeps its gate and its zero check.
        vm.expectRevert(bytes("NotBeneficiary"));
        pool.claimFees();
        vm.prank(address(e));
        vm.expectRevert(bytes("NoFeesToClaim"));
        pool.claimFees();

        // A deposit with no time elapsed transfers no fee and still goes through.
        token.mint(address(lp), 5 ether);
        lp.create(pool, 5 ether);
        assertEq(token.balanceOf(address(pool)), 1009.9 ether - 10.099 ether + 5 ether, "deposit pulled");
        assertEq(token.balanceOf(address(e)), 10.199 ether, "no extra fee");
    }

    /// The PoC's own fair path (claim, then deposit) gives the same 0.10 on the patched pool.
    function test_patched_claimThenDepositUnchanged() public {
        Exploit e = new Exploit();
        e.runAccruedFirst();
        assertEq(e.reserveToken().balanceOf(address(e)), 0.1 ether, "fair 0.10");
    }
}
