// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RevenueHandler.checkpoint()
// keeps `accountedRevenue[token]`, the revenue already recorded in epochRevenues and not
// yet paid out, and records only `thisBalance - accountedRevenue[token]` as new revenue.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/38111-insolvency-in-revenuehandlersol-because-unclaimed-revenue-is.sol";

// Patch verification for finding 38111 (RevenueHandler re-counts unclaimed revenue).
// The control (the insolvency happens on the original code) is the PoC's own test,
// test/38111-insolvency-in-revenuehandlersol-because-unclaimed-revenue-is_exp.sol.
//
// Run offline: forge test --offline -vv
contract RevenueHandlerInsolvencyPatchTest is Test {
    /// Same run, patched handler: the second checkpoint records 0 new revenue, so the
    /// exploit's check that claimable doubled fails and claimable stays equal to the balance.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RevenueHandler rh = e.revenueHandler();
        MockToken token = e.token();

        vm.expectRevert(bytes("harm not demonstrated: claimable should double with no new revenue"));
        e.run();

        // The same two checkpoints, outside the reverting run: claimable never exceeds the balance.
        rh.checkpoint();
        assertEq(rh.claimable(address(token)), 1000 ether, "epoch 1 records the 1000");
        rh.advanceEpoch();
        rh.checkpoint();
        uint256 claimable = rh.claimable(address(token));
        uint256 balance = token.balanceOf(address(rh));
        assertEq(rh.epochRevenues(2, address(token)), 0, "epoch 2 records no new revenue");
        assertEq(claimable, 1000 ether, "claimable not doubled");
        assertEq(balance, 1000 ether, "balance unchanged");
        assertLe(claimable, balance, "solvent: claimable <= balance");
        console2.log("patched claimable after 2 checkpoints", claimable);
        console2.log("real token balance", balance);
    }

    /// The patched handler still records real revenue: each deposit is counted once, in the
    /// epoch it arrived, and the recorded total always equals the tokens actually held.
    function test_patched_newRevenueCountedOnce() public {
        MockToken token = new MockToken();
        RevenueHandler rh = new RevenueHandler(address(token));

        token.mint(address(rh), 1000 ether);
        rh.checkpoint();
        assertEq(rh.epochRevenues(1, address(token)), 1000 ether, "epoch 1: 1000 arrived");
        assertEq(rh.accountedRevenue(address(token)), 1000 ether, "1000 accounted");

        // 500 more arrives in epoch 2: only the 500 is new revenue.
        token.mint(address(rh), 500 ether);
        rh.advanceEpoch();
        rh.checkpoint();
        assertEq(rh.epochRevenues(2, address(token)), 500 ether, "epoch 2: only the new 500");

        // A second checkpoint call in the same epoch is still a no-op.
        token.mint(address(rh), 1 ether);
        rh.checkpoint();
        assertEq(rh.epochRevenues(2, address(token)), 500 ether, "once per epoch");

        // Epoch 3 picks up the 1 that arrived late in epoch 2, and nothing else.
        rh.advanceEpoch();
        rh.checkpoint();
        assertEq(rh.epochRevenues(3, address(token)), 1 ether, "epoch 3: the late 1");

        // An epoch with no deposits records 0.
        rh.advanceEpoch();
        rh.checkpoint();
        assertEq(rh.epochRevenues(4, address(token)), 0, "epoch 4: nothing arrived");

        assertEq(rh.claimable(address(token)), 1501 ether, "claimable = every deposit once");
        assertEq(rh.claimable(address(token)), token.balanceOf(address(rh)), "claimable == balance");
    }
}
