// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RevenueHandler.checkpoint()
// records only the balance that arrived since the previous checkpoint
// (thisBalance - lastCheckpointedBalance[token]) instead of the whole balance.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi.sol";

// Patch verification for finding 38174 (RevenueHandler.checkpoint re-counts unclaimed revenue).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi_exp.sol.
//
// Run offline: forge test --offline -vv
contract RevenueHandlerCheckpointPatchTest is Test {
    /// Same attack, patched handler: the second checkpoint records 0 new revenue, so
    /// claimable stays at the 1000 DAI actually held and run()'s harm check reverts.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        RevenueHandler rh = exploit.revenueHandler();
        MockToken dai = exploit.dai();

        vm.expectRevert(bytes("harm not demonstrated: claimable should double after checkpoint #2"));
        exploit.run();

        // The reverted run left nothing recorded; replay the same three checkpoints
        // directly and check the accounting never exceeds the real balance.
        rh.checkpoint();
        assertEq(rh.claimable(address(dai)), 1000 ether, "checkpoint #1 records the 1000 DAI");
        rh.advanceEpoch();
        rh.checkpoint();
        assertEq(rh.epochRevenues(2, address(dai)), 0, "checkpoint #2 records nothing new");
        rh.advanceEpoch();
        rh.checkpoint();
        assertEq(rh.epochRevenues(3, address(dai)), 0, "checkpoint #3 records nothing new");

        uint256 balance = dai.balanceOf(address(rh));
        assertEq(balance, 1000 ether, "real balance unchanged");
        assertEq(rh.claimable(address(dai)), balance, "claimable == real balance, no shortfall");
    }

    /// Honest flow: revenue that genuinely arrives between checkpoints is still recorded,
    /// exactly once, in the epoch it arrives.
    function test_patched_newRevenueIsRecordedOnce() public {
        MockToken dai = new MockToken();
        RevenueHandler rh = new RevenueHandler(address(dai));
        dai.mint(address(rh), 1000 ether);

        rh.checkpoint();
        assertEq(rh.epochRevenues(1, address(dai)), 1000 ether, "epoch 1 revenue");

        dai.mint(address(rh), 500 ether); // genuinely new revenue
        rh.advanceEpoch();
        rh.checkpoint();
        assertEq(rh.epochRevenues(2, address(dai)), 500 ether, "epoch 2 records only the new 500");
        assertEq(rh.lastCheckpointedBalance(address(dai)), 1500 ether, "tracker follows the balance");

        assertEq(rh.claimable(address(dai)), 1500 ether, "claimable == 1000 + 500");
        assertEq(dai.balanceOf(address(rh)), 1500 ether, "fully backed by the real balance");
    }
}
