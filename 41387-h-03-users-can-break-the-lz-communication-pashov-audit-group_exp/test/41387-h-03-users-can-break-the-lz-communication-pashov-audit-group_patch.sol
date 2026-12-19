// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched copy: _blockingLzReceive keeps 30,000 gas for _storeFailedMessage
// instead of forwarding gasleft(). The Exploit and the burn loop are unchanged.
import {Exploit, Endpoint, LayerZeroImpl, DaoToken, Bob} from
    "../patch/src/test/41387-h-03-users-can-break-the-lz-communication-pashov-audit-group.sol";

// The control (the attack succeeds on the original code) is the PoC's own test,
// test/41387-h-03-users-can-break-the-lz-communication-pashov-audit-group_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Finding41387PatchTest is Test {
    /// Same attack, patched receiver: the failure store fits in the reserved gas,
    /// so the endpoint does not block the pathway and Exploit.run() fails its own check.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("pathway not blocked"));
        e.run();

        assertFalse(e.endpoint().blocked(), "pathway open");
        assertEq(e.lz().failedStored(), 0, "store rolled back with run()");
        assertEq(e.dao().balanceOf(address(e.bob())), 0, "bob not minted");
        assertEq(e.legitBalance(), 0, "next buyer untouched");
        assertEq(e.endpoint().delivered(), 0, "nothing committed");
    }

    /// An EOA buyer is still minted. The reserve is not taken from a call that returns early.
    function test_patched_eoaBuyerMints() public {
        DaoToken dao = new DaoToken();
        LayerZeroImpl lz = new LayerZeroImpl(dao);
        Endpoint endpoint = new Endpoint(lz);
        address eoa = address(0xB0B);

        endpoint.deliver(eoa);

        assertFalse(endpoint.blocked(), "not blocked");
        assertEq(endpoint.delivered(), 1, "delivered");
        assertEq(dao.balanceOf(eoa), 1, "minted");
        assertEq(lz.failedStored(), 0, "no failure");
        console.log("eoa balance", dao.balanceOf(eoa));
        console.log("eoa delivered", endpoint.delivered());
        console.log("eoa failedStored", lz.failedStored());
    }

    /// A reverting receiver stores one failed message and does not wedge the source.
    /// The next buyer is minted.
    function test_patched_failureStoredAndNextBuyerMints() public {
        DaoToken dao = new DaoToken();
        LayerZeroImpl lz = new LayerZeroImpl(dao);
        Endpoint endpoint = new Endpoint(lz);
        Bob bob = new Bob();
        address legit = address(0xB0B);

        endpoint.deliver(address(bob));
        assertFalse(endpoint.blocked(), "pathway open after grief");
        assertEq(lz.failedStored(), 1, "failure stored");
        assertEq(dao.balanceOf(address(bob)), 0, "bob not minted");
        assertEq(endpoint.delivered(), 1, "grief delivery handled");

        endpoint.deliver(legit);
        assertFalse(endpoint.blocked(), "pathway still open");
        assertEq(dao.balanceOf(legit), 1, "next buyer minted");
        assertEq(endpoint.delivered(), 2, "second delivery");
        assertEq(lz.failedStored(), 1, "honest mint stored nothing");

        console.log("failedStored", lz.failedStored());
        console.log("bob balance", dao.balanceOf(address(bob)));
        console.log("legit balance", dao.balanceOf(legit));
        console.log("delivered", endpoint.delivered());
        console.log("blocked", endpoint.blocked());
    }
}
