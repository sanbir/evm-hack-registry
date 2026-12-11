// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BaseMilestone.withdrawAdmin
// computes availableAmount as token.balanceOf(address(this)) - numTokensReservedForVesting,
// as OtterSec's remediation for OS-VTVL-ADV-06 asks. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/47911-inaccurate-withdrawable-token-amount-ottersec-none-vtvl-pdf.sol";

// Patch verification for finding 47911 (VTVL withdrawAdmin understates the withdrawable amount).
// The control (the owner is short-paid on the original code) is the PoC's own test,
// test/47911-inaccurate-withdrawable-token-amount-ottersec-none-vtvl-pdf_exp.sol.
//
// Run offline: forge test --offline -vv
contract InaccurateWithdrawablePatchTest is Test {
    uint256 internal constant BALANCE = 1000 ether;
    uint256 internal constant RESERVED = 400 ether;
    uint256 internal constant FAIR = 600 ether;

    /// Same run, patched milestone: withdrawAdmin pays the full 600, so the run's check that
    /// the owner got the short 200 fails and the run is rolled back. Replaying the same state
    /// by hand, the owner receives 600 and exactly the 400 reserved stays in the contract.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        BaseMilestone milestone = e.milestone();

        vm.expectRevert(bytes("withdrawn is not 200"));
        e.run();

        // The run was rolled back: nothing minted, nothing short-paid.
        assertEq(token.balanceOf(address(milestone)), 0, "run rolled back");
        assertEq(token.balanceOf(address(e)), 0, "owner was not short-paid");
        assertEq(milestone.lastWithdrawn(), 0, "no withdrawal recorded");

        // The same state the run builds: 1000 in the milestone, 400 reserved, owner = the Exploit.
        token.mint(address(milestone), BALANCE);
        assertEq(milestone.fairWithdrawable(), FAIR, "fair is 600");
        vm.prank(address(e));
        uint256 paid = milestone.withdrawAdmin();
        assertEq(paid, FAIR, "owner is paid the fair 600, not 200");
        assertEq(token.balanceOf(address(e)), FAIR, "owner received 600");
        assertEq(token.balanceOf(address(milestone)), RESERVED, "exactly the reserved 400 stays");
        assertEq(token.balanceOf(address(milestone)) - milestone.numTokensReservedForVesting(), 0, "no locked surplus");
        console2.log("patched withdrawAdmin paid");
        console2.log(paid);
    }

    /// The patched withdraw still serves the owner and never touches reserved tokens: a second
    /// call pays 0, a later top-up is withdrawable in full, and only the owner may withdraw.
    function test_patched_withdrawAdminNeverTouchesReserved() public {
        MockToken token = new MockToken();
        BaseMilestone m = new BaseMilestone(address(token));
        token.mint(address(m), BALANCE);

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("owner"));
        m.withdrawAdmin();

        assertEq(m.withdrawAdmin(), FAIR, "first withdraw: balance - reserved");
        assertEq(token.balanceOf(address(m)), RESERVED, "reserved left in place");

        assertEq(m.withdrawAdmin(), 0, "nothing unreserved left");
        assertEq(token.balanceOf(address(m)), RESERVED, "reserved still in place");

        token.mint(address(m), 50 ether);
        assertEq(m.withdrawAdmin(), 50 ether, "a top-up is withdrawable in full");
        assertEq(token.balanceOf(address(this)), FAIR + 50 ether, "owner total");
        assertEq(token.balanceOf(address(m)), RESERVED, "reserved never paid out");
        assertEq(m.lastWithdrawn(), 50 ether, "last withdrawal recorded");
    }
}
