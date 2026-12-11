// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): tSQD.registerTokenOnL2 requires
// msg.sender == OWNER, the token admin, as Pashov recommended (Ownable, owner-only). Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/31549-h-04-lack-of-access-control-on-tsqds-registertokenonl2-pasho.sol";

// Patch verification for finding 31549 (Pashov H-04, unrestricted tSQD.registerTokenOnL2).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/31549-h-04-lack-of-access-control-on-tsqds-registertokenonl2-pasho_exp.sol.
//
// Run offline: forge test --offline -vv
contract RegisterTokenOnL2PatchTest is Test {
    uint256 internal constant AMOUNT = 1000 ether;
    address internal constant DEPOSITOR = 0x000000000000000000000000000000000000bEEF;
    // Same value as tSQD.OWNER in the patched file (the constant is internal there).
    address internal constant OWNER = 0x000000000000000000000000000000000000AD01;

    /// Same attack, patched tSQD: the attacker's registration reverts with NOT_OWNER,
    /// so no counterpart is pinned and the bridge cannot mint the fake token.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        L1CustomGateway gateway = e.gateway();
        tSQD token = e.token();

        vm.expectRevert(bytes("NOT_OWNER"));
        e.run();

        assertEq(gateway.l1ToL2Token(address(token)), address(0), "nothing pinned");
        assertEq(e.router().tokenGateway(), address(0), "router not pointed");
        assertEq(e.fake().balanceOf(DEPOSITOR), 0, "no fake tokens credited");
        assertEq(e.fakeCredited(), 0, "fakeCredited stays 0");

        // A finalize now has no counterpart to mint at all (instead of minting the fake one).
        vm.expectRevert(bytes("NO_L2_TOKEN"));
        gateway.finalizeInboundTransfer(address(token), DEPOSITOR, AMOUNT);
    }

    /// The owner can still register the real L2 token; the bridge then pays the depositor
    /// 1000 real tSQD, and a later attacker registration still reverts.
    function test_patched_ownerRegistersRealToken() public {
        Exploit e = new Exploit();
        L1CustomGateway gateway = e.gateway();
        tSQD token = e.token();
        ArbToken realL2 = e.realL2(); // read before the prank (it would consume it)

        vm.prank(OWNER);
        token.registerTokenOnL2(address(realL2), 0, 0, 0, 0, 0, 0, 0, OWNER);
        assertEq(gateway.l1ToL2Token(address(token)), address(realL2), "owner pinned the real token");
        assertEq(e.router().tokenGateway(), address(gateway), "router points at the gateway");

        gateway.finalizeInboundTransfer(address(token), DEPOSITOR, AMOUNT);
        assertEq(realL2.balanceOf(DEPOSITOR), AMOUNT, "depositor receives 1000 real tSQD");
        assertEq(e.fake().balanceOf(DEPOSITOR), 0, "fake token untouched");

        // The callback flag is cleared after a registration, so the gateway's
        // isArbitrumEnabled callback works only inside registerTokenOnL2.
        vm.expectRevert(bytes("NOT_EXPECTED_CALL"));
        token.isArbitrumEnabled();

        vm.expectRevert(bytes("NOT_OWNER"));
        e.run();
        assertEq(gateway.l1ToL2Token(address(token)), address(realL2), "still the real token");
    }
}
