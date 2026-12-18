// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Ladle.moduleCall requires
// module.code.length > 0 before the delegatecall, the contract existence check Trail of Bits
// recommended (TOB-YP2-001). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/16975-lack-of-contract-existence-check-on-delegatecall-may-lead-to.sol";

/// A real module: runs in the Ladle's storage context through delegatecall and returns data.
contract EchoModule {
    function echo(uint256 x) external pure returns (uint256) {
        return x * 2;
    }

    function fail() external pure {
        revert("module reverted");
    }
}

// Patch verification for finding 16975 (Ladle.moduleCall delegatecalls a no-code module).
// The control (the false success happens on the original code) is the PoC's own test,
// test/16975-lack-of-contract-existence-check-on-delegatecall-may-lead-to_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding16975PatchTest is Test {
    address internal constant MISSING = address(0xBEEF);

    /// Same run, patched Ladle: the call into the no-code module is rejected, so the
    /// exploit's check that it was reported as a success fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("nonexistent module was rejected"));
        e.run();

        // The same state the exploit builds: 0xBEEF (no code) registered as a module.
        Ladle ladle = new Ladle();
        ladle.addModule(MISSING, true);
        assertTrue(ladle.modules(MISSING), "registered");
        assertEq(MISSING.code.length, 0, "no code at the module address");

        // moduleCall now reverts instead of reporting a successful module execution.
        vm.expectRevert(bytes("module has no code"));
        ladle.moduleCall(MISSING, bytes(""));
        assertEq(ladle.successfulCalls(), 0, "no false success recorded");

        // The exploit's own low-level call sees the failure too.
        (bool ok,) = address(ladle).call(abi.encodeWithSignature("moduleCall(address,bytes)", MISSING, bytes("")));
        assertFalse(ok, "call into a no-code module fails");
        assertEq(ladle.successfulCalls(), 0, "still no false success");
        console2.log("patched successfulCalls");
        console2.log(ladle.successfulCalls());
    }

    /// A registered module with code still works: its return data comes back, the call is
    /// counted, and a reverting module still bubbles its failure.
    function test_patched_registeredModuleStillWorks() public {
        Ladle ladle = new Ladle();
        EchoModule module = new EchoModule();
        ladle.addModule(address(module), true);

        bytes memory ret = ladle.moduleCall(address(module), abi.encodeCall(EchoModule.echo, (21)));
        assertEq(abi.decode(ret, (uint256)), 42, "module ran and returned data");
        assertEq(ladle.successfulCalls(), 1, "counted once");

        ret = ladle.moduleCall(address(module), abi.encodeCall(EchoModule.echo, (5)));
        assertEq(abi.decode(ret, (uint256)), 10, "second call");
        assertEq(ladle.successfulCalls(), 2, "counted twice");

        vm.expectRevert(bytes("module failed"));
        ladle.moduleCall(address(module), abi.encodeCall(EchoModule.fail, ()));
        assertEq(ladle.successfulCalls(), 2, "failed module call not counted");

        // The registry check still runs first.
        vm.expectRevert(bytes("unregistered"));
        ladle.moduleCall(address(0xCAFE), bytes(""));
    }
}
