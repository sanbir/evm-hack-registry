// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingManager's
// _processConfirmation quotes kHYPEToHYPE(request.kHYPEAmount) at confirm time
// instead of returning the hypeAmount stored by queueWithdrawal. Everything else is
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58554-h-02-users-who-queue-withdrawal-before-a-slashing-event-disa.sol";

// Patch verification for finding 58554 (Kinetiq H-02, withdrawal paid at the pre-slash rate).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58554-h-02-users-who-queue-withdrawal-before-a-slashing-event-disa_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58554PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched StakingManager. Exploit.run() requires the early confirm to
    /// have taken the stored 75 HYPE; it now gets the post-slash share, so run() reverts.
    /// The same steps replayed one by one show both withdrawals paid from the 75 HYPE.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("early took 75"));
        e.run();
        assertEq(address(e.manager()), address(0), "run rolled back");

        // The attack's steps, in the same order, against the patched manager.
        Hype hype = new Hype();
        KHYPE kHype = new KHYPE();
        StakingManager manager = new StakingManager(hype, kHype);
        LateUser late = new LateUser();
        kHype.mint(address(this), 50 ether);
        kHype.mint(address(late), 20 ether);
        hype.mint(address(manager), 105 ether);
        kHype.approve(address(manager), type(uint256).max);
        late.approve(kHype, address(manager));
        manager.seed(105 ether, 70 ether);

        manager.queueWithdrawal(50 ether);
        assertEq(manager.owed(address(this), 0), 75 ether, "queue still stores the pre-slash quote");
        manager.slash(30 ether);
        late.queue(manager, 20 ether);
        assertEq(manager.owed(address(late), 0), 21_428_571_428_571_428_571, "late quote after the slash");

        manager.confirmWithdrawal(0);
        uint256 earlyPaid = hype.balanceOf(address(this));
        assertEq(earlyPaid, 53_571_428_571_428_571_428, "early is paid the post-slash share, not 75");
        assertEq(hype.balanceOf(address(manager)), 21_428_571_428_571_428_572, "reserve left for the late request");

        assertTrue(late.confirm(manager, 0), "late confirm succeeds");
        uint256 latePaid = hype.balanceOf(address(late));
        assertEq(latePaid, 21_428_571_428_571_428_572, "late is paid its share");
        assertEq(earlyPaid + latePaid, 75 ether, "the 75 HYPE reserve is split");
        assertEq(hype.balanceOf(address(manager)), 0, "reserve fully paid out");
        assertEq(manager.totalHYPE(), 0, "accounting matches the balance");
        assertEq(manager.totalKHYPE(), 0, "all kHYPE burned");
    }

    /// Without a slash the patched confirm pays exactly the queued quote (1 kHYPE = 1.5 HYPE),
    /// and a confirmed request cannot be confirmed twice.
    function test_patched_withdrawalWithoutSlashPaysQueuedRate() public {
        Hype hype = new Hype();
        KHYPE kHype = new KHYPE();
        StakingManager manager = new StakingManager(hype, kHype);
        LateUser late = new LateUser();
        kHype.mint(address(this), 50 ether);
        kHype.mint(address(late), 20 ether);
        hype.mint(address(manager), 105 ether);
        kHype.approve(address(manager), type(uint256).max);
        late.approve(kHype, address(manager));
        manager.seed(105 ether, 70 ether);

        manager.queueWithdrawal(50 ether);
        late.queue(manager, 20 ether);
        assertEq(manager.owed(address(this), 0), 75 ether, "queued quote");

        manager.confirmWithdrawal(0);
        assertEq(hype.balanceOf(address(this)), 75 ether, "paid the queued 75");
        assertEq(kHype.balanceOf(address(manager)), 20 ether, "50 kHYPE burned");

        vm.expectRevert(bytes("No valid withdrawal request"));
        manager.confirmWithdrawal(0);

        assertTrue(late.confirm(manager, 0), "late confirm succeeds");
        assertEq(hype.balanceOf(address(late)), 30 ether, "late paid 20 * 1.5");
        assertEq(hype.balanceOf(address(manager)), 0, "reserve paid out");
        assertEq(manager.totalHYPE(), 0, "accounting matches the balance");
    }
}
