// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VeRAACToken.rewardPerToken()
// divides by the live totalVotingPower instead of the totalVotingPowerAtNotify snapshot,
// as Pashov's C-06 recommends. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/66160-c-06-stale-total-voting-power-snapshot-leads-to-incorrect-re.sol";

// Patch verification for finding 66160 (Regnum Aurum C-06, stale voting-power snapshot).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66160-c-06-stale-total-voting-power-snapshot-leads-to-incorrect-re_exp.sol.
//
// Run offline: forge test --offline -vv
contract StaleSnapshotPatchTest is Test {
    uint256 constant NOTIFIED = 100_000_000;

    /// Same run, patched rewardPerToken: Bob and Alice are each owed half the reward, so
    /// the Exploit's check that the reward is over-accounted fails and the run reverts.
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

    /// Both lockers can claim their fair half; the contract keeps only rounding dust.
    function test_patched_bothLockersClaimTheirShare() public {
        Exploit e = new Exploit();
        e.setupPositions();
        vm.warp(block.timestamp + 7 days);

        VeRAACToken ve = e.ve();
        ERC20Mini usdt = e.usdt();
        e.bob().claim(ve, address(usdt));
        e.alice().claim(ve, address(usdt));
        emit log_named_uint("bob paid", usdt.balanceOf(address(e.bob())));
        emit log_named_uint("alice paid", usdt.balanceOf(address(e.alice())));
        assertEq(usdt.balanceOf(address(e.bob())), 49_999_900, "bob paid");
        assertEq(usdt.balanceOf(address(e.alice())), 49_999_900, "alice paid");
        assertEq(usdt.balanceOf(address(ve)), 200, "dust left");
        // A repeat claim has nothing left to pay.
        Staker bob = e.bob();
        assertEq(ve.earned(address(bob), address(usdt)), 0, "bob settled");
        vm.expectRevert(bytes("zero"));
        bob.claim(ve, address(usdt));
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
