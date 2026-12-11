// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VeRAACToken.rewardPerToken()
// divides by the live totalVotingPower instead of the totalVotingPowerAtNotify snapshot, and
// lock() checkpoints the reward index (and the locker's accrual) before it changes the voting
// power. Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/66339-c-06-stale-total-voting-power-snapshot-leads-to-incorrect-re.sol";

// Patch verification for finding 66339 (Regnum Aurum C-06, stale voting-power snapshot).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66339-c-06-stale-total-voting-power-snapshot-leads-to-incorrect-re_exp.sol.
//
// Run offline: forge test --offline -vv
contract StaleSnapshot66339PatchTest is Test {
    uint256 constant NOTIFIED = 100_000_000;

    /// Same run, patched veRAACToken: Bob and Alice are each owed half the reward, so the
    /// Exploit's check that the reward is over-accounted fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.setupPositions();
        vm.warp(block.timestamp + 7 days);

        VeRAACToken ve = e.ve();
        address usdt = address(e.usdt());
        uint256 bobOwed = ve.earned(address(e.bob()), usdt);
        uint256 aliceOwed = ve.earned(address(e.alice()), usdt);
        emit log_named_uint("bob earned", bobOwed);
        emit log_named_uint("alice earned", aliceOwed);
        assertEq(bobOwed, 49_999_900, "bob owed half");
        assertEq(aliceOwed, 49_999_900, "alice owed half");
        assertLe(bobOwed + aliceOwed, NOTIFIED, "claims fit the notified reward");

        vm.expectRevert(bytes("not over-accounted"));
        e.run();

        // Nothing was over-paid: Bob got no inflated share, the rewards are still in the contract.
        assertEq(e.usdt().balanceOf(address(e.bob())), 0, "bob not overpaid");
        assertEq(e.usdt().balanceOf(address(e.alice())), 0, "alice untouched");
        assertEq(e.usdt().balanceOf(address(ve)), NOTIFIED, "rewards intact");
    }

    /// Both lockers of the PoC's setup can claim their fair half; only rounding dust remains.
    function test_patched_bothLockersClaimTheirShare() public {
        Exploit e = new Exploit();
        e.setupPositions();
        vm.warp(block.timestamp + 7 days);

        VeRAACToken ve = e.ve();
        ERC20Mini usdt = e.usdt();
        Staker bob = e.bob();
        bob.claim(ve, address(usdt));
        e.alice().claim(ve, address(usdt));
        emit log_named_uint("bob paid", usdt.balanceOf(address(bob)));
        emit log_named_uint("alice paid", usdt.balanceOf(address(e.alice())));
        assertEq(usdt.balanceOf(address(bob)), 49_999_900, "bob paid");
        assertEq(usdt.balanceOf(address(e.alice())), 49_999_900, "alice paid");
        assertEq(usdt.balanceOf(address(ve)), 200, "dust left");
        // A repeat claim has nothing left to pay.
        assertEq(ve.earned(address(bob), address(usdt)), 0, "bob settled");
        vm.expectRevert(bytes("zero"));
        bob.claim(ve, address(usdt));
    }

    /// Bob claims mid-period, then Alice locks. The checkpoint in lock() keeps Bob's first
    /// five days at the old supply and starts Alice at that point: Bob gets 5/7 + 1/7 of the
    /// reward, Alice 1/7, every claim pays and the total stays within the notified amount.
    /// (Dividing by the live supply without the checkpoint would re-price Bob's already-claimed
    /// days at 200 and make his next earned() underflow while Alice is owed more than is left.)
    function test_patched_claimThenLaterLockStaysSolvent() public {
        ERC20Mini raac = new ERC20Mini();
        ERC20Mini usdt = new ERC20Mini();
        VeRAACToken ve = new VeRAACToken(raac);
        Staker bob = new Staker();
        Staker alice = new Staker();
        raac.mint(address(bob), 100 ether);
        raac.mint(address(alice), 100 ether);
        usdt.mint(address(this), NOTIFIED);

        bob.fundAndLock(raac, ve, 100 ether);
        usdt.approve(address(ve), NOTIFIED);
        ve.notifyRewardAmount(address(usdt), NOTIFIED);
        uint256 start = block.timestamp;

        vm.warp(start + 5 days);
        bob.claim(ve, address(usdt));
        uint256 bobFirst = usdt.balanceOf(address(bob));
        alice.fundAndLock(raac, ve, 100 ether);
        assertEq(ve.earned(address(alice), address(usdt)), 0, "alice starts from her lock");

        vm.warp(start + 7 days);
        bob.claim(ve, address(usdt));
        alice.claim(ve, address(usdt));
        uint256 bobPaid = usdt.balanceOf(address(bob));
        uint256 alicePaid = usdt.balanceOf(address(alice));
        emit log_named_uint("bob first claim (day 5)", bobFirst);
        emit log_named_uint("bob total", bobPaid);
        emit log_named_uint("alice total", alicePaid);
        emit log_named_uint("left in veRAACToken", usdt.balanceOf(address(ve)));

        assertApproxEqAbs(bobFirst, NOTIFIED * 5 / 7, 1_000, "bob: 5 days alone");
        assertApproxEqAbs(bobPaid, NOTIFIED * 6 / 7, 1_000, "bob: 5 days alone + half of 2");
        assertApproxEqAbs(alicePaid, NOTIFIED / 7, 1_000, "alice: half of the last 2 days");
        assertLe(bobPaid + alicePaid, NOTIFIED, "never more than notified");
    }

    /// With no lock after notification the live supply equals the snapshot, so a lone
    /// locker still earns the whole reward, as before the patch.
    function test_patched_loneLockerEarnsWholeReward() public {
        ERC20Mini raac = new ERC20Mini();
        ERC20Mini usdt = new ERC20Mini();
        VeRAACToken ve = new VeRAACToken(raac);
        Staker bob = new Staker();
        raac.mint(address(bob), 100 ether);
        bob.fundAndLock(raac, ve, 100 ether);
        usdt.mint(address(this), NOTIFIED);
        usdt.approve(address(ve), NOTIFIED);
        ve.notifyRewardAmount(address(usdt), NOTIFIED);

        vm.warp(block.timestamp + 7 days);
        bob.claim(ve, address(usdt));
        assertEq(usdt.balanceOf(address(bob)), 99_999_900, "lone locker paid in full");
        assertEq(usdt.balanceOf(address(ve)), 100, "dust left");
    }
}
