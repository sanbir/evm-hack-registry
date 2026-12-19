// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): assertGovernanceApproved
// is gated by flashEnabled, the access control Behodler shipped in limbo commit
// b215ce9. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/42453-h-01-lack-of-access-control-on-assertgovernanceapproved-can.sol";

/// Stands in for a Governable target: flash governance calls the arbiter from the
/// governed contract, passing the user as sender and the governed contract as target.
contract FlashGovCaller {
    FlashGovernanceArbiter public immutable arbiter;

    constructor(FlashGovernanceArbiter arbiter_) {
        arbiter = arbiter_;
    }

    function pull(address user, bool emergency) external {
        arbiter.assertGovernanceApproved(user, address(this), emergency);
    }
}

// Patch verification for finding 42453 (assertGovernanceApproved has no access control).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42453-h-01-lack-of-access-control-on-assertgovernanceapproved-can_exp.sol.
//
// Run offline: forge test --offline -vv
contract AssertGovernanceApprovedPatchTest is Test {
    uint256 constant DEPOSIT = 100 ether;

    /// Same attack, patched arbiter: the unauthorized caller is rejected before
    /// transferFrom, so the victim keeps the deposit and nothing is locked.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        EYE eye = exploit.eye();
        FlashGovernanceArbiter arbiter = exploit.arbiter();
        Victim victim = exploit.victim();

        assertEq(eye.balanceOf(address(victim)), DEPOSIT, "setup: victim funded");
        assertEq(eye.balanceOf(address(arbiter)), 0, "setup: arbiter empty");

        vm.expectRevert(bytes("LIMBO: EP"));
        exploit.run();

        assertEq(eye.balanceOf(address(victim)), DEPOSIT, "victim keeps the deposit");
        assertEq(eye.balanceOf(address(arbiter)), 0, "arbiter holds nothing");
        (, uint256 amount, uint256 unlockTime,) = arbiter.pendingFlashDecision(exploit.TARGET(), address(victim));
        assertEq(amount, 0, "no pending decision");
        assertEq(unlockTime, 0, "nothing locked");
        assertEq(exploit.victimBalanceAfter(), 0, "run() did not record harm");
    }

    /// A governed contract can still pull an approving user's deposit, and that
    /// user can withdraw after the lock expires. An unlisted caller still reverts.
    function test_patched_governedCallerLocksAndUserWithdraws() public {
        EYE eye = new EYE();
        DaoStub dao = new DaoStub();
        FlashGovernanceArbiter arbiter = new FlashGovernanceArbiter(address(dao));
        arbiter.configureFlashGovernance(address(eye), DEPOSIT, 1 days, false);

        FlashGovCaller caller = new FlashGovCaller(arbiter);
        address[] memory governables = new address[](1);
        bool[] memory flags = new bool[](1);
        governables[0] = address(caller);
        flags[0] = true;
        arbiter.setGoverned(governables, flags);
        assertTrue(arbiter.governed(address(caller)), "caller enabled");

        address alice = address(0xA11CE);
        eye.mint(alice, DEPOSIT);
        vm.prank(alice);
        eye.approve(address(arbiter), type(uint256).max);

        vm.prank(address(0xB0B));
        vm.expectRevert(bytes("LIMBO: EP"));
        arbiter.assertGovernanceApproved(alice, address(caller), true);
        assertEq(eye.balanceOf(alice), DEPOSIT, "unlisted caller cannot pull");

        vm.prank(alice);
        caller.pull(alice, true);

        assertEq(eye.balanceOf(alice), 0, "deposit pulled for the approving user");
        assertEq(eye.balanceOf(address(arbiter)), DEPOSIT, "arbiter holds the deposit");
        (, uint256 amount, uint256 unlockTime,) = arbiter.pendingFlashDecision(address(caller), alice);
        assertEq(amount, DEPOSIT, "pending amount recorded");
        assertGt(unlockTime, block.timestamp, "deposit locked");

        vm.prank(alice);
        vm.expectRevert(bytes("Limbo: Flashgovernance decision pending."));
        arbiter.withdrawGovernanceAsset(address(caller), address(eye));

        vm.warp(unlockTime + 1);
        vm.prank(alice);
        arbiter.withdrawGovernanceAsset(address(caller), address(eye));
        assertEq(eye.balanceOf(alice), DEPOSIT, "user recovered the deposit");
        assertEq(eye.balanceOf(address(arbiter)), 0, "arbiter released the deposit");
    }
}
