// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched copy: Accounting.bond requires the user's approval when the caller is
// not the user. That is the sender half of the check AccountingExtension shipped
// (git 1197c328). The control on the original code is
// test/41804-a-users-balance-can-be-bonded-against-their-will-trailofbits_exp.sol.
import {
    Exploit,
    Token,
    Accounting,
    ResponseModule,
    Oracle,
    Request,
    Response
} from "../patch/src/test/41804-a-users-balance-can-be-bonded-against-their-will-trailofbits.sol";

contract Finding41804PatchTest is Test {
    address internal constant ALICE = 0x000000000000000000000000000000000000a11c;
    bytes32 internal constant REQUEST = keccak256("alice-request");

    /// Same attack, patched accounting: Eve is not an approved caller, so bond reverts
    /// and Alice's 1,000 BOND stays in the accounting contract.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.accounting().freeBalance(ALICE), 1000 ether, "setup free");
        assertEq(e.accounting().approvedToBond(ALICE, address(e)), false, "eve not approved");
        assertEq(e.token().balanceOf(address(e.accounting())), 1000 ether, "setup tokens");

        vm.expectRevert(bytes("AccountingExtension_NotAllowed"));
        e.run();

        assertEq(e.accounting().freeBalance(ALICE), 1000 ether, "alice still free");
        assertEq(e.accounting().bonded(ALICE), 0, "nothing bonded");
        assertEq(e.token().balanceOf(address(e)), 0, "caller got nothing");
        assertEq(e.token().balanceOf(address(e.accounting())), 1000 ether, "tokens stay");
    }

    /// Alice proposing for herself still bonds her own balance. That path does not
    /// need an approval: the caller and the user are the same address.
    function test_patched_ownProposalStillBonds() public {
        (Token token, Accounting accounting, ResponseModule module, Oracle oracle) = _fresh();

        vm.prank(ALICE);
        oracle.proposeResponse(_request(module, accounting, address(0xBEEF)), _response());

        assertEq(accounting.freeBalance(ALICE), 0, "free consumed");
        assertEq(accounting.bonded(ALICE), 1000 ether, "bonded to alice");
        assertEq(token.balanceOf(ALICE), 1000 ether, "alice received 1000");
        assertEq(token.balanceOf(address(accounting)), 0, "accounting paid out");
        assertEq(module.lastBonded(), 1000 ether, "module recorded 1000");
    }

    /// A caller Alice has approved can still bond her balance. The approval is the
    /// grant AccountingExtension.approveModule records.
    function test_patched_approvedCallerCanBond() public {
        (Token token, Accounting accounting, ResponseModule module, Oracle oracle) = _fresh();

        vm.prank(ALICE);
        accounting.approveModule(address(this));
        assertTrue(accounting.approvedToBond(ALICE, address(this)), "approved");

        oracle.proposeResponse(_request(module, accounting, address(this)), _response());

        assertEq(accounting.freeBalance(ALICE), 0, "free consumed");
        assertEq(accounting.bonded(ALICE), 1000 ether, "bonded");
        assertEq(token.balanceOf(address(this)), 1000 ether, "approved caller received 1000");
        assertEq(token.balanceOf(address(accounting)), 0, "accounting paid out");
        assertEq(module.lastBonded(), 1000 ether, "module recorded 1000");
    }

    function _fresh() internal returns (Token token, Accounting accounting, ResponseModule module, Oracle oracle) {
        token = new Token();
        accounting = new Accounting(token);
        module = new ResponseModule();
        oracle = new Oracle();
        accounting.setModule(address(module));
        token.mint(address(accounting), 1000 ether);
        accounting.credit(ALICE, 1000 ether);
    }

    function _request(ResponseModule module, Accounting accounting, address dispute)
        internal
        pure
        returns (Request memory)
    {
        return Request({
            responseModule: address(module),
            disputeModule: dispute,
            accounting: address(accounting),
            requestId: REQUEST
        });
    }

    function _response() internal pure returns (Response memory) {
        return Response({proposer: ALICE, requestId: REQUEST});
    }
}
