// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): USSD.mintRebalancer() and
// USSD.burnRebalancer() carry onlyBalancer, the fix USSD shipped in ussd-contracts commit
// 58d1fe0, with the rebalancer address set through an onlyControl setRebalancer().
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/19137-h-8-lack-of-access-control-for-mintrebalancer-and-burnrebala.sol";

// Patch verification for finding 19137 (no access control on mintRebalancer / burnRebalancer).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/19137-h-8-lack-of-access-control-for-mintrebalancer-and-burnrebala_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19137PatchTest is Test {
    address constant BALANCER = address(0xB0BA);
    address constant OUTSIDER = address(0xBAD);

    /// Same attack, patched USSD: the unprivileged mintRebalancer call reverts "bal",
    /// so no unbacked USSD is minted and the collateral factor stays at the peg.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MiniToken token = exploit.token();
        USSD ussd = exploit.ussd();
        assertEq(ussd.collateralFactor(), 1e6, "setup: peg at 1.0");

        vm.expectRevert(bytes("bal"));
        exploit.run();

        assertEq(token.totalSupply(), exploit.START_SUPPLY(), "no unbacked supply");
        assertEq(token.balanceOf(address(ussd)), 0, "no unbacked inventory");
        assertEq(ussd.collateralFactor(), 1e6, "peg holds");
        assertEq(exploit.cfAfter(), 0, "run rolled back");
    }

    /// The rebalancer still works: once the controller sets it, it can mint and burn
    /// the contract's USSD inventory, and nobody else can.
    function test_patched_rebalancerCanMintAndBurn() public {
        MiniToken token = new MiniToken("USSD", "USSD");
        token.mint(address(0xBEEF), 1000e18);
        USSD ussd = new USSD(address(token), 1000e18); // this test is the controller

        // Only the controller can appoint the rebalancer.
        vm.prank(OUTSIDER);
        vm.expectRevert(bytes("ctrl"));
        ussd.setRebalancer(OUTSIDER);
        ussd.setRebalancer(BALANCER);
        assertEq(ussd.rebalancer(), BALANCER, "rebalancer set");

        // The rebalancer mints onto the contract (peg-up leg) ...
        vm.prank(BALANCER);
        ussd.mintRebalancer(250e18);
        assertEq(token.balanceOf(address(ussd)), 250e18, "minted to USSD");
        assertEq(token.totalSupply(), 1250e18, "supply after mint");
        assertEq(ussd.collateralFactor(), 800000, "factor 1000/1250");

        // ... and burns from it (peg-down leg).
        vm.prank(BALANCER);
        ussd.burnRebalancer(100e18);
        assertEq(token.balanceOf(address(ussd)), 150e18, "burned from USSD");
        assertEq(token.totalSupply(), 1150e18, "supply after burn");

        // Everyone else is still locked out, the controller included.
        vm.prank(OUTSIDER);
        vm.expectRevert(bytes("bal"));
        ussd.mintRebalancer(1);
        vm.prank(OUTSIDER);
        vm.expectRevert(bytes("bal"));
        ussd.burnRebalancer(1);
        vm.expectRevert(bytes("bal"));
        ussd.mintRebalancer(1);
        assertEq(token.totalSupply(), 1150e18, "supply unchanged");
    }
}
