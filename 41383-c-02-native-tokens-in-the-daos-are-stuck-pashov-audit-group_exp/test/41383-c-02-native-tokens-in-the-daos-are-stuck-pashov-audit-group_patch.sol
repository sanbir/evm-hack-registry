// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateProposalAndExecution
// takes _value, is payable, and forwards it with call{value: _value}, the change
// StationX shipped on ERC20DAO. The patched Exploit names the 1 ETH deposit as
// _value on its execution call (the only change to it), because that is the
// patched function's signature.
import "../patch/src/test/41383-c-02-native-tokens-in-the-daos-are-stuck-pashov-audit-group.sol";

// Patch verification for finding 41383 (native deposits stuck on the DAO).
// The control (the deposit stays and the sink records 0) is the PoC's own test,
// test/41383-c-02-native-tokens-in-the-daos-are-stuck-pashov-audit-group_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41383PatchTest is Test {
    /// Same run, patched DAO: the execution call forwards the 1 ETH to the sink, so
    /// the PoC's own check require(forwarded == 0, "value moved") reverts. The deposit
    /// is no longer stuck; the whole run rolls back with that revert.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e), 1 ether);
        assertEq(address(e.dao()).balance, 0, "setup: dao empty");
        assertEq(address(e).balance, 1 ether, "setup: buyer holds the 1 ETH");

        vm.expectRevert(bytes("value moved"));
        e.run();

        assertEq(address(e.dao()).balance, 0, "deposit rolled back");
        assertEq(address(e).balance, 1 ether, "buyer still holds the 1 ETH");
        assertEq(e.sink().received(), 0, "sink got nothing");
        assertEq(e.forwarded(), 0, "revert rolled back the recorded forward");
        assertEq(e.stillThere(), 0, "revert rolled back the recorded balance");
        console2.log("patched dao balance");
        console2.log(address(e.dao()).balance);
        console2.log("patched buyer balance");
        console2.log(address(e).balance);

        // The same two steps outside run(): the deposit lands, and the execution
        // call moves all of it to the sink, leaving nothing stuck on the DAO.
        vm.prank(address(e));
        e.factory()._buyGovernanceTokenERC20DAO{value: 1 ether}(1 ether);
        assertEq(address(e.dao()).balance, 1 ether, "deposit landed");
        vm.prank(address(e));
        e.dao().updateProposalAndExecution(address(e.sink()), abi.encodeWithSelector(Sink.take.selector), 1 ether);
        assertEq(e.sink().received(), 1 ether, "sink received the deposit");
        assertEq(address(e.dao()).balance, 0, "nothing stuck on the dao");
        console2.log("sink received outside run()");
        console2.log(e.sink().received());
    }

    /// An honest execution names the amount. Zero sends nothing; more than the
    /// balance reverts and leaves the deposit; 1 ETH moves the deposit to the sink.
    function test_patched_namedValueMovesTheDeposit() public {
        Exploit e = new Exploit();
        vm.deal(address(this), 1 ether);
        ERC20DAO dao = e.dao();
        Sink sink = e.sink();

        e.factory()._buyGovernanceTokenERC20DAO{value: 1 ether}(1 ether);
        assertEq(address(dao).balance, 1 ether, "deposit landed");

        bytes memory data = abi.encodeWithSelector(Sink.take.selector);
        dao.updateProposalAndExecution(address(sink), data, 0);
        assertEq(sink.received(), 0, "zero value sends nothing");
        assertEq(address(dao).balance, 1 ether, "deposit still there");

        vm.expectRevert(bytes(""));
        dao.updateProposalAndExecution(address(sink), data, 1 ether + 1);
        assertEq(address(dao).balance, 1 ether, "failed send leaves the deposit");
        assertEq(sink.received(), 0, "failed send pays the sink nothing");

        dao.updateProposalAndExecution(address(sink), data, 1 ether);
        assertEq(sink.received(), 1 ether, "sink received the deposit");
        assertEq(address(dao).balance, 0, "dao no longer holds it");
        console2.log("named value forwarded");
        console2.log(sink.received());
    }

    /// Attaching fresh ETH and naming that amount forwards it without spending
    /// the deposit already sitting on the DAO.
    function test_patched_attachedValueLeavesTheDeposit() public {
        Exploit e = new Exploit();
        vm.deal(address(this), 1.5 ether);
        ERC20DAO dao = e.dao();
        Sink sink = e.sink();

        e.factory()._buyGovernanceTokenERC20DAO{value: 1 ether}(1 ether);
        assertEq(address(dao).balance, 1 ether, "deposit landed");

        bytes memory data = abi.encodeWithSelector(Sink.take.selector);
        dao.updateProposalAndExecution{value: 0.5 ether}(address(sink), data, 0.5 ether);

        assertEq(sink.received(), 0.5 ether, "fresh value forwarded");
        assertEq(address(dao).balance, 1 ether, "deposit untouched");
        console2.log("deposit left on dao");
        console2.log(address(dao).balance);
        console2.log("fresh value forwarded");
        console2.log(sink.received());
    }
}
