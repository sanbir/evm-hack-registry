// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeCollector._processDistributions
// approves the Treasury and calls Treasury.deposit() for the treasury share instead of
// safeTransfer'ing it, as the CodeHawks report recommends. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57207-treasury-balance-tracking-bypass-in-feecollector-codehawks-r.sol";

// Patch verification for finding 57207 (FeeCollector bypasses Treasury.deposit).
// The control (the 1000 RAAC gets locked on the original code) is the PoC's own test,
// test/57207-treasury-balance-tracking-bypass-in-feecollector-codehawks-r_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57207PatchTest is Test {
    /// Same run, patched collector: the distribution is booked in the Treasury, so the
    /// exploit's check that the accounted balance stayed 0 fails and the run reverts.
    /// Replaying the same steps shows the 1000 RAAC is accounted and withdrawable.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Treasury treasury = e.treasury();
        FeeCollector collector = e.collector();
        Payer payer = e.payer();

        vm.expectRevert(bytes("accounted"));
        e.run();

        // The run was rolled back: nothing was moved and nothing is stuck.
        assertEq(token.balanceOf(address(treasury)), 0, "treasury untouched");
        assertEq(token.balanceOf(address(payer)), 1000 ether, "payer keeps its RAAC");
        assertEq(e.stuck(), 0, "no stuck amount recorded");

        // The same steps, one by one: pay 1000 RAAC in, distribute as the fee admin.
        payer.pay(collector, token, 1000 ether);
        vm.prank(address(e));
        collector.distributeCollectedFees();

        assertEq(token.balanceOf(address(collector)), 0, "collector emptied");
        assertEq(token.balanceOf(address(treasury)), 1000 ether, "actual");
        assertEq(treasury.getBalance(address(token)), 1000 ether, "accounted = actual");

        // The withdraw that reverted InsufficientBalance on the original code now pays out.
        treasury.withdraw(address(token), 1000 ether, address(e));
        assertEq(token.balanceOf(address(e)), 1000 ether, "1000 RAAC recovered");
        assertEq(token.balanceOf(address(treasury)), 0, "treasury swept");
        assertEq(treasury.getBalance(address(token)), 0, "accounted cleared");
        console2.log("patched accounted balance after distribution: 1000 ether, withdrawn in full");
    }

    /// The patched collector still serves repeated fee rounds: every distribution is added to
    /// the Treasury's books, the allowance is used up, and the collector is emptied each time.
    function test_patched_repeatedDistributionsAreAccounted() public {
        Token token = new Token();
        Treasury treasury = new Treasury();
        FeeCollector collector = new FeeCollector(token, address(treasury), address(this));
        Payer payer = new Payer();
        token.mint(address(payer), 1000 ether);

        payer.pay(collector, token, 600 ether);
        assertEq(collector.collected(), 600 ether, "collected");
        collector.distributeCollectedFees();
        assertEq(collector.collected(), 0, "collected reset");
        assertEq(treasury.getBalance(address(token)), 600 ether, "round 1 booked");
        assertEq(token.allowance(address(collector), address(treasury)), 0, "allowance consumed");

        payer.pay(collector, token, 400 ether);
        collector.distributeCollectedFees();
        assertEq(treasury.getBalance(address(token)), 1000 ether, "round 2 booked");
        assertEq(token.balanceOf(address(treasury)), 1000 ether, "books match tokens");
        assertEq(token.balanceOf(address(collector)), 0, "collector empty");

        // An empty distribution is a no-op (deposit(0) would revert InvalidAmount).
        collector.distributeCollectedFees();
        assertEq(treasury.getBalance(address(token)), 1000 ether, "unchanged");

        // Only the admin may distribute.
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("admin"));
        collector.distributeCollectedFees();

        treasury.withdraw(address(token), 250 ether, address(0xCAFE));
        assertEq(token.balanceOf(address(0xCAFE)), 250 ether, "partial withdraw");
        assertEq(treasury.getBalance(address(token)), 750 ether, "remaining booked");
    }
}
