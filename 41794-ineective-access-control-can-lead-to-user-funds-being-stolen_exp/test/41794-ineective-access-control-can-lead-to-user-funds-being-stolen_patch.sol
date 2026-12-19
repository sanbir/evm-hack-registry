// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: releasePledge accepts only the module pinned in the constructor
// (address(0xBEEF)), then still checks that module is listed on the request.
import "../patch/src/test/41794-ineective-access-control-can-lead-to-user-funds-being-stolen.sol";

// The control (the attack succeeds on the original code) is the PoC's own test,
// test/41794-ineective-access-control-can-lead-to-user-funds-being-stolen_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract BondEscalationAccountingPatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        BondEscalationAccounting accounting = exploit.accounting();
        BondEscalationAccounting control = exploit.control();
        MockERC20 token = exploit.token();

        assertEq(token.balanceOf(address(accounting)), 100_000 ether, "setup: escrow funded");
        assertEq(accounting.pledged(), 100_000 ether, "setup: pledged");
        assertEq(exploit.stolen(), 0);

        vm.expectRevert(BondEscalationAccounting_UnauthorizedCaller.selector);
        exploit.run();

        assertEq(token.balanceOf(address(accounting)), 100_000 ether, "escrow intact");
        assertEq(accounting.pledged(), 100_000 ether, "pledge accounting intact");
        assertEq(token.balanceOf(address(exploit)), 0, "attacker received nothing");
        assertEq(exploit.stolen(), 0);
        assertEq(token.balanceOf(address(control)), 100_000 ether, "control escrow intact");
        assertEq(control.pledged(), 100_000 ether);
    }

    /// The pinned module can release a pledge on a request that lists it.
    /// A caller who only listed themselves cannot, and the pin is not enough
    /// for a request that lists someone else.
    function test_patched_pinnedModuleCanRelease() public {
        Oracle oracle = new Oracle();
        MockERC20 token = new MockERC20();
        BondEscalationAccounting accounting = new BondEscalationAccounting(oracle, token, true);
        token.mint(address(accounting), 100_000 ether);

        assertTrue(accounting.openRequests(), "constructor flag unchanged");
        assertTrue(accounting.authorizedCallers(address(0xBEEF)), "module pinned");
        assertFalse(accounting.authorizedCallers(address(this)), "deployer is not a module");

        bytes32 dispute = keccak256("dispute");
        oracle.createRequest(dispute, address(0xBEEF));
        vm.prank(address(0xBEEF));
        accounting.releasePledge(dispute, address(0xBEEF), 40_000 ether);

        assertEq(token.balanceOf(address(0xBEEF)), 40_000 ether, "module received the release");
        assertEq(token.balanceOf(address(accounting)), 60_000 ether, "remainder stays escrowed");
        assertEq(accounting.pledged(), 60_000 ether, "pledge accounting decreased");

        address eve = address(0xE11E);
        bytes32 eveRequest = keccak256("eve");
        oracle.createRequest(eveRequest, eve);
        assertTrue(oracle.allowedModule(eveRequest, eve), "self-created request still lists eve");

        vm.prank(eve);
        vm.expectRevert(BondEscalationAccounting_UnauthorizedCaller.selector);
        accounting.releasePledge(eveRequest, eve, 1);
        assertEq(accounting.pledged(), 60_000 ether, "unpinned caller moved nothing");
        assertEq(token.balanceOf(eve), 0);

        vm.prank(address(0xBEEF));
        vm.expectRevert(AccountingExtension_UnauthorizedModule.selector);
        accounting.releasePledge(eveRequest, address(0xBEEF), 1);
        assertEq(accounting.pledged(), 60_000 ether, "unlisted request paid nothing");
        assertEq(token.balanceOf(address(0xBEEF)), 40_000 ether, "earlier release stands");
    }
}
