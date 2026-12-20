// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): batchRelease credits
// userReleased and transfers the cached releasable amount in one loop, as Halborn
// recommended and BlockDAG recorded as implemented. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/52680-no-token-distribution-in-batchrelease-due-to-premature-state.sol";

// Patch verification for finding 52680 (batchRelease two-loop skips transfers).
// The control (the users stay unpaid on the original code) is the PoC's own test,
// test/52680-no-token-distribution-in-batchrelease-due-to-premature-state_exp.sol.
//
// Run offline: forge test --offline -vv
contract BatchReleasePatchTest is Test {
    /// Same run, patched vesting: batchRelease pays user1 1000e18 and user2 2000e18,
    /// so the exploit's check that user1 still holds 0 reverts and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockBDAG token = e.token();
        TreasuryVesting vesting = e.vesting();

        vm.expectRevert(bytes("user1 got tokens (should not)"));
        e.run();

        // The run was rolled back: accounting is still 0 and the admin still holds the 3000e18.
        assertEq(vesting.totalReleased(), 0, "release rolled back");
        assertEq(token.balanceOf(address(e.user1())), 0, "user1 unpaid after rollback");
        assertEq(token.balanceOf(address(e.user2())), 0, "user2 unpaid after rollback");
        assertEq(token.balanceOf(address(e)), 3000 ether, "admin inventory restored");

        // The same allocations the exploit builds now pay out in full.
        address[] memory users = new address[](2);
        users[0] = address(e.user1());
        users[1] = address(e.user2());
        bytes32 category = vesting.EARLY_BIRD_CATEGORY();
        vm.prank(address(e));
        vesting.batchRelease(category, users);

        assertEq(token.balanceOf(address(e.user1())), 1000 ether, "user1 paid");
        assertEq(token.balanceOf(address(e.user2())), 2000 ether, "user2 paid");
        assertEq(token.balanceOf(address(e)), 0, "admin inventory spent");
        assertEq(vesting.totalReleased(), 3000 ether, "accounting matches transfers");
        assertEq(vesting.getReleasableAmount(address(e.user1()), vesting.EARLY_BIRD_CATEGORY()), 0, "user1 fully released");
        assertEq(vesting.getReleasableAmount(address(e.user2()), vesting.EARLY_BIRD_CATEGORY()), 0, "user2 fully released");
    }

    /// Honest batchRelease still works: two users receive their allocations, a second
    /// call pays nothing more, a stranger cannot release, and an empty list reverts.
    function test_patched_batchReleasePaysUsers() public {
        MockBDAG token = new MockBDAG();
        TreasuryVesting vesting = new TreasuryVesting(token);
        address user1 = address(0xA11);
        address user2 = address(0xB22);
        bytes32 category = vesting.EARLY_BIRD_CATEGORY();

        vesting.allocateTokens(user1, category, 1000 ether);
        vesting.allocateTokens(user2, category, 2000 ether);
        token.mint(address(this), 3000 ether);
        token.approve(address(vesting), 3000 ether);

        address[] memory users = new address[](2);
        users[0] = user1;
        users[1] = user2;
        vesting.batchRelease(category, users);

        assertEq(token.balanceOf(user1), 1000 ether, "user1 paid");
        assertEq(token.balanceOf(user2), 2000 ether, "user2 paid");
        assertEq(token.balanceOf(address(this)), 0, "admin inventory spent");
        assertEq(vesting.totalReleased(), 3000 ether, "totalReleased");
        assertEq(vesting.userReleased(user1, category), 1000 ether, "user1 credited");
        assertEq(vesting.userReleased(user2, category), 2000 ether, "user2 credited");

        vesting.batchRelease(category, users);
        assertEq(token.balanceOf(user1), 1000 ether, "no double pay user1");
        assertEq(token.balanceOf(user2), 2000 ether, "no double pay user2");
        assertEq(vesting.totalReleased(), 3000 ether, "totalReleased unchanged");

        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("admin"));
        vesting.batchRelease(category, users);

        address[] memory empty = new address[](0);
        vm.expectRevert(bytes("Empty users array"));
        vesting.batchRelease(category, empty);
    }
}
