// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): validatePrices is
// payable, the change Relative Finance shipped for Halborn finding 51984.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/51984-pyth-missing-payable.sol";

// Patch verification for finding 51984 (validatePrices is not payable).
// The control (a 1 wei call fails and Exploit.success is true) is the PoC's
// own test, test/51984-pyth-missing-payable_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding51984PatchTest is Test {
    /// Same attack, patched victim: the 1 wei call to validatePrices succeeds,
    /// so Exploit.success stays false and the fee sits on the victim.
    function test_patched_exploitBlocked() public {
        vm.deal(address(this), 1 ether);
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();

        e.attack{value: 1 wei}();

        assertFalse(e.success(), "paid validatePrices still failed");
        assertEq(address(bug).balance, 1, "victim did not keep the 1 wei fee");
        assertEq(address(e).balance, 0, "exploit kept the fee");

        console2.log("patched success");
        console2.log(e.success());
        console2.log("patched victim balance");
        console2.log(address(bug).balance);
        console2.log("patched exploit balance");
        console2.log(address(e).balance);
    }

    /// An honest caller can invoke validatePrices with or without ETH.
    function test_patched_validatePricesAcceptsFee() public {
        Vulnerable bug = new Vulnerable();

        bug.validatePrices();
        assertEq(address(bug).balance, 0, "zero-value call changed the balance");

        (bool ok,) = address(bug).call{value: 1 wei}(abi.encodeWithSignature("validatePrices()"));
        assertTrue(ok, "paid validatePrices reverted");
        assertEq(address(bug).balance, 1, "victim did not keep the 1 wei");

        bug.validatePrices{value: 2 wei}();
        assertEq(address(bug).balance, 3, "second paid call did not add 2 wei");

        console2.log("honest victim balance");
        console2.log(address(bug).balance);
    }
}
