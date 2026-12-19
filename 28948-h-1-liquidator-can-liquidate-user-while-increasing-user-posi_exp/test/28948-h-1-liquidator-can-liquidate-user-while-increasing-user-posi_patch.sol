// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: a protected order must strictly decrease the position.
// run() still asks for 1_000_000. liquidate() is the same update with a
// caller-chosen size, so a close from 1 to 0 can still settle.
import "../patch/src/test/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi.sol";

// Patch verification for finding 28948 (liquidation can increase a position).
// The control (the increase succeeds on the original code) is the PoC's own test,
// test/28948-h-1-liquidator-can-liquidate-user-while-increasing-user-posi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding28948PatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(Exploit.MarketInvalidProtectionError.selector);
        e.run();

        assertEq(e.closable(), 0, "closable unchanged");
        assertEq(e.position(), 0, "position not increased");
        assertFalse(e.liquidated(), "liquidation not committed");
        assertFalse(e.harmed(), "harm not committed");
        console2.log("patched position");
        console2.log(e.position());
        console2.log("patched liquidated");
        console2.log(e.liquidated() ? uint256(1) : uint256(0));
    }

    /// A protected close from the settled size 1 down to 0 still settles.
    /// The same size and the 1_000_000 increase do not.
    function test_patched_decreasingLiquidationCloses() public {
        Exploit e = new Exploit();

        vm.expectRevert(Exploit.MarketInvalidProtectionError.selector);
        e.liquidate(1_000_000);
        assertEq(e.position(), 0, "increase rolled back");
        assertFalse(e.liquidated(), "increase not settled");
        assertFalse(e.harmed(), "increase not marked");

        vm.expectRevert(Exploit.MarketInvalidProtectionError.selector);
        e.liquidate(1);
        assertEq(e.position(), 0, "flat order rolled back");
        assertFalse(e.liquidated(), "flat order not settled");

        vm.recordLogs();
        e.liquidate(0);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1, "one Proof");
        assertEq(logs[0].topics[0], keccak256("Proof(uint256)"), "Proof topic");
        assertEq(abi.decode(logs[0].data, (uint256)), 0, "Proof position");

        assertEq(e.closable(), 0, "closable is 0");
        assertEq(e.position(), 0, "closed to 0");
        assertTrue(e.liquidated(), "close settled");
        assertFalse(e.harmed(), "close is not an increase");
        console2.log("honest position");
        console2.log(e.position());
        console2.log("honest harmed");
        console2.log(e.harmed() ? uint256(1) : uint256(0));
        console2.log("honest liquidated");
        console2.log(e.liquidated() ? uint256(1) : uint256(0));
    }
}
