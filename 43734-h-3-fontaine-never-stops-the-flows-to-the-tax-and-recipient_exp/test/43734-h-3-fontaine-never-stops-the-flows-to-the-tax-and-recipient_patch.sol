// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: Fontaine.terminateUnlock stops the flows, reclaims the Superfluid
// deposit buffer, and forwards the leftover to the recipient (fluid PR #8).
// The control is the PoC's own test in the original file.
import "../patch/src/test/43734-h-3-fontaine-never-stops-the-flows-to-the-tax-and-recipient.sol";

contract FontaineBufferLossPatchTest is Test {
    /// Same Exploit.run() as the original. run() still opens the flows and
    /// settles the free balance; terminateUnlock then reclaims the buffer.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        uint256 lockedAfterRun = e.fluid().lockedBuffer(address(e.fontaine()));
        uint256 receivedAfterRun =
            e.fluid().balanceOf(address(e.recipient())) + e.fluid().balanceOf(address(e.taxPool()));
        assertGt(lockedAfterRun, 3 ether, "buffer reserved during the unlock");
        assertEq(receivedAfterRun + lockedAfterRun, e.UNLOCK_AMOUNT(), "conservation after settle");
        assertLt(receivedAfterRun, e.UNLOCK_AMOUNT(), "buffer not yet paid out");

        e.fontaine().terminateUnlock();

        uint256 locked = e.fluid().lockedBuffer(address(e.fontaine()));
        uint256 received =
            e.fluid().balanceOf(address(e.recipient())) + e.fluid().balanceOf(address(e.taxPool()));
        assertEq(locked, 0, "buffer reclaimed");
        assertEq(e.fluid().balanceOf(address(e.fontaine())), 0, "fontaine emptied");
        assertEq(received, e.UNLOCK_AMOUNT(), "recipient+tax receive the full unlock");
        assertEq(
            e.fluid().balanceOf(address(e.recipient())),
            receivedAfterRun - e.fluid().balanceOf(address(e.taxPool())) + lockedAfterRun,
            "leftover buffer forwarded to recipient"
        );
    }

    /// Honest unlock: initialize still reserves the buffer, settle still pays
    /// the free balance, and terminateUnlock returns the rest to the recipient.
    function test_patched_terminateUnlockReclaimsBuffer() public {
        MockFluid fluid = new MockFluid();
        address tax = address(0x71A1);
        address rec = address(0x4EC1);
        Fontaine f = new Fontaine(fluid, tax);
        fluid.mint(address(f), 10_000 ether);

        f.initialize(rec, int96(int256(2e14)), int96(int256(22222222222222)));
        uint256 buf = fluid.lockedBuffer(address(f));
        assertGt(buf, 0, "buffer reserved on open");
        assertEq(fluid.balanceOf(address(f)) + buf, 10_000 ether, "conservation on open");

        fluid.settleStream(address(f));
        uint256 streamed = fluid.balanceOf(rec) + fluid.balanceOf(tax);
        assertEq(streamed + buf, 10_000 ether, "only free balance streamed");
        assertEq(fluid.lockedBuffer(address(f)), buf, "buffer still held while flows are open");

        f.terminateUnlock();
        assertEq(fluid.lockedBuffer(address(f)), 0, "buffer reclaimed");
        assertEq(fluid.balanceOf(address(f)), 0, "fontaine emptied");
        assertEq(fluid.balanceOf(rec) + fluid.balanceOf(tax), 10_000 ether, "full unlock paid out");
        assertEq(fluid.balanceOf(rec), streamed - fluid.balanceOf(tax) + buf, "buffer sent to recipient");
    }
}
