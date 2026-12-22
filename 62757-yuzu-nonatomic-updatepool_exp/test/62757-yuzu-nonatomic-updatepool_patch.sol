// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updatePool() runs only
// while the pool is paused and donate() only while it is not, as in YuzuILP after
// the H-02 fix (updatePool gained `whenPaused`; deposits and redemptions were
// already `whenNotPaused`). Everything else is the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/62757-yuzu-nonatomic-updatepool.sol";

// Patch verification for finding 62757 (non-atomic updatePool sandwich).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62757-yuzu-nonatomic-updatepool_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62757PatchTest is Test {
    /// Same attack, patched Vulnerable: the donation still lands, but the pool
    /// update in the same sequence reverts because user operations are live.
    /// The whole attack reverts, so the reserve stays 100 and success stays false.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();

        vm.expectRevert(Vulnerable.ExpectedPause.selector);
        e.attack();

        assertEq(bug.reserve(), 100, "the inserted donation was rolled back");
        assertFalse(e.success(), "the pool update never returned the shifted value");
        assertFalse(bug.paused(), "the attack did not change the pause state");
    }

    /// Honest flow: user operations run while unpaused; the admin pauses, the pool
    /// update reads the settled reserve, nothing can change it meanwhile, and user
    /// operations resume after unpause.
    function test_patched_updatePoolWhilePausedStillWorks() public {
        Vulnerable bug = new Vulnerable();
        address user = address(0xA11CE);

        vm.prank(user);
        bug.donate(100);
        assertEq(bug.reserve(), 200, "deposit works while unpaused");

        bug.pause();
        assertEq(bug.updatePool(), 5, "pool update while paused reads the settled reserve: 1000 / 200");

        vm.prank(user);
        vm.expectRevert(Vulnerable.EnforcedPause.selector);
        bug.donate(100);
        assertEq(bug.updatePool(), 5, "no user operation can move the value during the update window");

        bug.unpause();
        vm.prank(user);
        bug.donate(300);
        assertEq(bug.reserve(), 500, "user operations resume after unpause");

        vm.expectRevert(Vulnerable.ExpectedPause.selector);
        bug.updatePool();
    }

    /// Only the admin (the deployer) can open the update window.
    function test_patched_onlyAdminCanPause() public {
        Vulnerable bug = new Vulnerable();

        vm.prank(address(0xBAD));
        vm.expectRevert(Vulnerable.Unauthorized.selector);
        bug.pause();
        assertFalse(bug.paused(), "a non-admin cannot pause");

        bug.pause();
        assertTrue(bug.paused(), "the admin can pause");

        vm.prank(address(0xBAD));
        vm.expectRevert(Vulnerable.Unauthorized.selector);
        bug.unpause();
        assertTrue(bug.paused(), "a non-admin cannot unpause");
    }
}
