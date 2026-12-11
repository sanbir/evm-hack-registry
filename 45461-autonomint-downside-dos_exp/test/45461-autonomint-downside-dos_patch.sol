// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): setDownside (the model of
// CDS.updateDownsideProtected) is gated by onlyBorrowingContract, so only the protocol's
// borrowing contract can book downside protection. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/45461-autonomint-downside-dos.sol";

// Patch verification for finding 45461 (anyone can set downsideProtected and DoS CDS).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45461-autonomint-downside-dos_exp.sol.
//
// Run offline: forge test --offline -vv
contract DownsideProtectedPatchTest is Test {
    /// Same attack, patched CDS model: the attacker's setDownside call reverts, so
    /// downsideProtected stays 0 and settlement keeps working.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Vulnerable cds = exploit.bug();
        assertEq(cds.downsideProtected(), 0, "setup: no downside booked");

        vm.expectRevert(Vulnerable.CDS_OnlyBorrowCancall.selector);
        exploit.attack();

        assertEq(cds.downsideProtected(), 0, "downsideProtected not inflated");
        assertFalse(exploit.success(), "attacker recorded no DoS");
        // Settlement (deposit/withdraw path in CDS) is still available to users.
        assertEq(cds.settle(1), 1, "settle(1) still works");
        assertEq(cds.settle(1_000e18), 1_000e18, "settle still works for large amounts");
    }

    /// An outside caller cannot book downside protection directly either.
    function test_patched_untrustedCallerCannotSetDownside() public {
        Vulnerable cds = new Vulnerable();
        vm.prank(address(0xBAD));
        vm.expectRevert(Vulnerable.CDS_OnlyBorrowCancall.selector);
        cds.setDownside(1);
        assertEq(cds.downsideProtected(), 0, "unchanged");
    }

    /// The borrowing contract still books downside protection, and settlement deducts it.
    function test_patched_borrowingContractBooksDownside() public {
        Vulnerable cds = new Vulnerable();
        vm.prank(cds.BORROWING());
        cds.setDownside(40e18);
        assertEq(cds.downsideProtected(), 40e18, "downside booked by borrowing");
        assertEq(cds.settle(100e18), 60e18, "settlement deducts the booked downside");
    }
}
