// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ForwarderHashedTimelockERC20.route()
// requires msg.sender == owner, the permission check SatsBridge shipped in commit 05ea0763.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/46080-permissionless-route-creation-leads-to-contract-dos-and-toke.sol";

// Patch verification for finding 46080 (permissionless route creation in the SatsBridge forwarder).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/46080-permissionless-route-creation-leads-to-contract-dos-and-toke_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46080PatchTest is Test {
    bytes32 constant PREIMAGE = keccak256("malicious-preimage");

    /// Same attack, patched forwarder: the attacker's route() reverts, so the forwarder stays in
    /// its initial state, keeps its 100 tokens, and the admin can still sweep them.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 token = e.token();
        ForwarderHashedTimelockERC20 f = e.forwarder();
        assertEq(token.balanceOf(address(f)), 100 ether, "setup: forwarder holds 100");

        vm.expectRevert(bytes("Only owner can set outgoing transfers"));
        e.run();

        // Nothing was routed or stolen.
        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(f)), 100 ether, "forwarder keeps 100");
        assertEq(uint256(f.state()), uint256(ForwarderHashedTimelockERC20.State.Init), "still initial");
        assertEq(f.counterparty(), address(0), "no counterparty");
        assertEq(f.timelock(), 0, "no timelock");

        // The admin sweep still works.
        e.admin().sweep(f, address(token), address(this), 100 ether);
        assertEq(token.balanceOf(address(this)), 100 ether, "admin recovered 100");
        assertEq(token.balanceOf(address(f)), 0, "forwarder swept");
    }

    /// A non-owner cannot open a route in either direction, so neither the DoS nor the theft is
    /// reachable by flipping `incoming` (this reduction's settle() always pays the counterparty
    /// out of the forwarder's own balance).
    function test_patched_nonOwnerCannotRouteEitherDirection() public {
        ERC20 token = new ERC20();
        ForwarderHashedTimelockERC20 f = new ForwarderHashedTimelockERC20(address(0xA11CE));
        token.mint(address(f), 100 ether);
        bytes32 lock = sha256(abi.encodePacked(PREIMAGE));

        vm.expectRevert(bytes("Only owner can set outgoing transfers"));
        f.route(address(this), false, lock, type(uint256).max, address(token), 100 ether);
        vm.expectRevert(bytes("Only owner can set outgoing transfers"));
        f.route(address(this), true, lock, type(uint256).max, address(token), 100 ether);

        assertEq(uint256(f.state()), uint256(ForwarderHashedTimelockERC20.State.Init), "still initial");
        assertEq(token.balanceOf(address(f)), 100 ether, "forwarder keeps 100");
    }

    /// The owner can still route an outgoing payment, and the counterparty is paid on settle.
    function test_patched_ownerRouteAndSettleStillWork() public {
        ERC20 token = new ERC20();
        ForwarderHashedTimelockERC20 f = new ForwarderHashedTimelockERC20(address(this));
        token.mint(address(f), 100 ether);
        address payee = address(0xBEEF);
        bytes32 lock = sha256(abi.encodePacked(PREIMAGE));

        f.route(payee, false, lock, block.timestamp + 1 days, address(token), 40 ether);
        assertEq(uint256(f.state()), uint256(ForwarderHashedTimelockERC20.State.Routed), "routed");
        assertEq(f.counterparty(), payee, "counterparty set by owner");

        vm.expectRevert(bytes("hash"));
        f.settle(bytes32(uint256(1)));

        vm.prank(address(0xCAFE)); // anyone holding the preimage can settle
        f.settle(PREIMAGE);
        assertEq(uint256(f.state()), uint256(ForwarderHashedTimelockERC20.State.Settled), "settled");
        assertEq(token.balanceOf(payee), 40 ether, "payee paid 40");
        assertEq(token.balanceOf(address(f)), 60 ether, "forwarder keeps the rest");
    }

    /// The admin sweep of an unrouted forwarder still works on the patched contract.
    function test_patched_adminSweepStillWorks() public {
        ERC20 token = new ERC20();
        Admin admin = new Admin();
        ForwarderHashedTimelockERC20 f = new ForwarderHashedTimelockERC20(address(admin));
        token.mint(address(f), 100 ether);
        admin.sweep(f, address(token), address(this), 100 ether);
        assertEq(token.balanceOf(address(this)), 100 ether, "swept");
        assertEq(token.balanceOf(address(f)), 0, "forwarder empty");
    }
}
