// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): tSQD.registerTokenOnL2 is
// restricted to the token's owner with an Ownable-style `onlyOwner` modifier, as the
// audit recommends. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import {Exploit, tSQD, L1CustomGateway, L1GatewayRouter, BridgeUser} from
    "../patch/src/test/58248-h-04-lack-of-access-control-on-tsqds-registertokenonl2-pasho.sol";

// Patch verification for finding 58248 (Subsquid H-04, unrestricted registerTokenOnL2).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58248-h-04-lack-of-access-control-on-tsqds-registertokenonl2-pasho_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58248PatchTest is Test {
    address constant SINK = address(0xD00d); // the dead L2 address the attacker registers
    address constant CORRECT_L2 = address(0xC0FFEE); // the L2 token the owner intends

    /// Same attack, patched token: the attacker's registration reverts, nothing is
    /// recorded in the gateway, and the owner can still register the correct L2 token.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        tSQD token = e.token();
        L1CustomGateway gateway = e.gateway();
        L1GatewayRouter router = e.router();

        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        e.run();

        // Nothing was registered: the gateway is not locked to the dead address.
        assertEq(gateway.l1ToL2Token(address(token)), address(0), "gateway mapping untouched");
        assertEq(router.l1TokenToGateway(address(token)), address(0), "router untouched");
        assertEq(e.registeredL2(), address(0), "no attacker registration");
        assertEq(token.balanceOf(SINK), 0, "nothing sent to the dead address");

        // The front-run no longer bricks the bridge: the owner registers the correct L2.
        address owner = e.OWNER();
        vm.prank(owner);
        token.registerTokenOnL2(CORRECT_L2, 0, 0, 0, 0, 0, 0, 0, owner);
        assertEq(gateway.l1ToL2Token(address(token)), CORRECT_L2, "owner registered the correct L2");
        emit log_named_address("registered L2 after blocked attack (owner)", gateway.l1ToL2Token(address(token)));
    }

    /// The owner's registration still works and honest deposits reach the correct L2
    /// destination; any other caller is rejected.
    function test_patched_ownerRegistersAndBridgeRoutesCorrectly() public {
        Exploit e = new Exploit();
        tSQD token = e.token();
        L1CustomGateway gateway = e.gateway();
        L1GatewayRouter router = e.router();
        BridgeUser user = e.user();
        address owner = e.OWNER();

        // A non-owner (an EOA this time) is rejected.
        vm.prank(address(0xA77AC4));
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        token.registerTokenOnL2(SINK, 0, 0, 0, 0, 0, 0, 0, address(0xA77AC4));

        // The owner registers the token and the router points at the custom gateway.
        vm.prank(owner);
        token.registerTokenOnL2(CORRECT_L2, 0, 0, 0, 0, 0, 0, 0, owner);
        assertEq(gateway.l1ToL2Token(address(token)), CORRECT_L2, "L2 counterpart registered");
        assertEq(router.l1TokenToGateway(address(token)), address(gateway), "router -> custom gateway");

        // An honest 1000 tSQD deposit is escrowed and routed to the correct L2 destination.
        token.mint(address(user), 1000 ether);
        user.bridge(1000 ether);
        assertEq(token.balanceOf(CORRECT_L2), 1000 ether, "deposit routed to the correct L2");
        assertEq(token.balanceOf(SINK), 0, "nothing at the dead address");
        assertEq(token.balanceOf(address(user)), 0, "depositor's tokens escrowed");
    }
}
