// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Gateway.register() first
// requires msg.value to cover genesisCircSupply + collateral, so one native payment can
// no longer satisfy both per-asset lock() checks. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {Gateway, OverMarker, Exploit} from
    "../patch/src/test/65095-h-08-permissionless-creation-of-new-subnets-under-gateway-wi.sol";

// Patch verification for finding 65095 (Recall gateway: one native payment booked as
// both genesis supply and collateral). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/65095-h-08-permissionless-creation-of-new-subnets-under-gateway-wi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65095PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched Gateway: register(1000, 1000) with 1000 of value reverts,
    /// so nothing is booked and the over-booked marker is never minted.
    function test_patched_exploitBlocked() public {
        vm.deal(address(this), 1000 ether);
        Exploit e = new Exploit();

        vm.expectRevert(bytes("Insufficient funds"));
        e.run{value: 1000 ether}();

        // The whole run is rolled back: no gateway, no marker, the 1000 stays with the caller.
        assertEq(address(e.gateway()), address(0), "no gateway left behind");
        assertEq(address(e.marker()), address(0), "no marker minted");
        assertEq(address(this).balance, 1000 ether, "payment returned");
        assertEq(address(e).balance, 0, "exploit holds nothing");

        // The same underpaid registration made directly books nothing either.
        Gateway g = new Gateway();
        vm.expectRevert(bytes("Insufficient funds"));
        g.register{value: 1000 ether}(1000 ether, 1000 ether);
        assertEq(g.circSupply(), 0, "no supply booked");
        assertEq(g.stake(), 0, "no stake booked");
        assertEq(address(g).balance, 0, "no cash held");
    }

    /// An honest subnet that pays for both locks registers as before, and the books
    /// match the cash.
    function test_patched_fullPaymentRegisters() public {
        vm.deal(address(this), 2000 ether);
        Gateway g = new Gateway();
        g.register{value: 2000 ether}(1000 ether, 1000 ether);
        assertEq(g.circSupply(), 1000 ether, "supply booked");
        assertEq(g.stake(), 1000 ether, "stake booked");
        assertEq(g.received(), 2000 ether, "cash received");
        assertEq(g.checks(), 2, "both locks ran");
        assertEq(g.circSupply() + g.stake(), address(g).balance, "books == cash");
    }

    /// A single-asset registration (collateral only) still needs only its own amount.
    function test_patched_collateralOnlyRegisters() public {
        vm.deal(address(this), 1000 ether);
        Gateway g = new Gateway();
        g.register{value: 1000 ether}(0, 1000 ether);
        assertEq(g.circSupply(), 0, "no supply");
        assertEq(g.stake(), 1000 ether, "stake booked");
        assertEq(g.received(), 1000 ether, "cash received");
        assertEq(g.checks(), 1, "one lock ran");
    }

    receive() external payable {}
}
