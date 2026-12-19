// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched CallbackModule: finalizeRequest calls prophetCallback(data) instead of
// executing data. Exploit is otherwise the same contract as the PoC.
import {
    Exploit,
    Accounting
} from "../patch/src/test/41800-use-of-low-level-calls-can-compromise-access-control-trailof.sol";

contract HonestCallback {
    bytes public received;
    address public sender;

    function prophetCallback(bytes calldata data) external returns (bytes memory) {
        received = data;
        sender = msg.sender;
        return data;
    }
}

// The control (the attack succeeds on the original code) is
// test_exploit_callback_pays_victim_bond_to_attacker in
// test/41800-use-of-low-level-calls-can-compromise-access-control-trailof_exp.sol.
contract Finding41800PatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("attacker received the bond"));
        e.run();

        uint256 attackerBal = e.token().balanceOf(address(e));
        uint256 bond = e.accounting().bonded(e.VICTIM());
        uint256 accountingBal = e.token().balanceOf(address(e.accounting()));
        console2.log("attacker balance", attackerBal);
        console2.log("victim bond", bond);
        console2.log("accounting balance", accountingBal);
        assertEq(attackerBal, 0, "attacker got nothing");
        assertEq(bond, 1000 ether, "bond intact");
        assertEq(accountingBal, 1000 ether, "accounting holds the bond");
    }

    function test_patched_callbackDeliversDataAndKeepsBond() public {
        Exploit e = new Exploit();
        Accounting accounting = e.accounting();
        address victim = e.VICTIM();
        HonestCallback cb = new HonestCallback();
        bytes memory payload = abi.encodeWithSignature("notify(uint256)", uint256(42));

        vm.expectRevert(bytes("onlyAllowedModule"));
        accounting.pay(victim, address(this), 1 ether);

        e.oracle().finalize(abi.encode(address(cb), payload));

        assertEq(cb.received(), payload, "payload delivered");
        assertEq(cb.sender(), address(e.module()), "module is the caller");
        assertEq(accounting.bonded(e.VICTIM()), 1000 ether, "bond intact");
        assertEq(e.token().balanceOf(address(accounting)), 1000 ether, "tokens intact");
        assertEq(e.token().balanceOf(address(e)), 0, "attacker received nothing");
        console2.log("callback sender", cb.sender());
        console2.log("bond after honest callback", accounting.bonded(e.VICTIM()));
    }
}
