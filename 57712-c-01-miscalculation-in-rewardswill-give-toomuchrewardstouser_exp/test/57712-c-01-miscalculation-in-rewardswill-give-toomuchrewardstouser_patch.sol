// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardsVault.syncRewards computes
// nextRewards = yieldEth - accountedRewards (the cumulative total already booked), the change
// Mystic shipped in stPlumeRewardsLegacy.syncRewards (yieldEth - rewardsEth). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57712-c-01-miscalculation-in-rewardswill-give-toomuchrewardstouser.sol";

// Patch verification for AuditVault finding 57712 (Mystic Finance syncRewards).
// The control (the over-booking happens on the original code) is the PoC's own test,
// test/57712-c-01-miscalculation-in-rewardswill-give-toomuchrewardstouser_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57712PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched vault: every cycle books exactly the 10 YLD of new yield, so the
    /// exploit's check that cycle 3 booked the inflated 20 fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken yieldToken = e.yieldToken();
        RewardsVault vault = e.vault();

        vm.expectRevert(bytes("c3 inflated"));
        e.run();

        // Rolled back: nothing reached the sink, nothing was over-booked.
        assertEq(yieldToken.balanceOf(SINK), 0, "sink gets nothing");
        assertEq(vault.accountedRewards(), 0, "nothing booked");
        assertEq(e.attackerPaid(), 0, "no payout recorded");

        // The same steps without the exploit's assertions: two equal stakers, three 10 YLD
        // cycles, the first staker withdraws first. Each staker gets exactly 15 YLD.
        VictimStaker victim = new VictimStaker();
        vault.join();
        victim.join(vault);
        yieldToken.mint(address(this), 30 ether);
        yieldToken.approve(address(vault), type(uint256).max);
        for (uint256 i; i < 3; i++) {
            vault.donate(10 ether);
            vault.syncRewards();
            assertEq(vault.lastRewardAmount(), 10 ether, "each cycle books 10");
        }
        assertEq(vault.accountedRewards(), 30 ether, "30 booked on 30 deposited");
        vault.withdraw();
        victim.withdraw(vault);
        assertEq(vault.paid(address(this)), 15 ether, "first withdrawer gets its fair 15");
        assertEq(vault.paid(address(victim)), 15 ether, "second staker gets its fair 15");
        assertEq(yieldToken.balanceOf(address(vault)), 0, "vault fully paid out, no shortfall");
        console2.log("patched: accounted, first withdrawer, second staker");
        console2.log(vault.accountedRewards());
        console2.log(vault.paid(address(this)));
        console2.log(vault.paid(address(victim)));
    }

    /// Uneven cycles, an empty cycle and three stakers: the vault books exactly the yield
    /// that arrived and every staker is paid an equal share of it.
    function test_patched_unevenCyclesSplitExactly() public {
        MiniToken yieldToken = new MiniToken();
        RewardsVault vault = new RewardsVault(yieldToken);
        VictimStaker a = new VictimStaker();
        VictimStaker b = new VictimStaker();
        VictimStaker c = new VictimStaker();
        a.join(vault);
        b.join(vault);
        c.join(vault);
        yieldToken.mint(address(this), 30 ether);
        yieldToken.approve(address(vault), type(uint256).max);

        vault.donate(6 ether);
        vault.syncRewards();
        assertEq(vault.accountedRewards(), 6 ether, "cycle 1");
        assertEq(vault.lastRewardAmount(), 6 ether, "cycle 1 reward");

        vault.syncRewards(); // no new yield
        assertEq(vault.accountedRewards(), 6 ether, "empty cycle books nothing");
        assertEq(vault.lastRewardAmount(), 0, "empty cycle reward");

        vault.donate(9 ether);
        vault.syncRewards();
        assertEq(vault.accountedRewards(), 15 ether, "cycle 3");
        assertEq(vault.lastRewardAmount(), 9 ether, "cycle 3 reward");

        vault.donate(15 ether);
        vault.syncRewards();
        assertEq(vault.accountedRewards(), 30 ether, "books equal the yield deposited");

        a.withdraw(vault);
        b.withdraw(vault);
        c.withdraw(vault);
        assertEq(vault.paid(address(a)), 10 ether, "a");
        assertEq(vault.paid(address(b)), 10 ether, "b");
        assertEq(vault.paid(address(c)), 10 ether, "c");
        assertEq(yieldToken.balanceOf(address(vault)), 0, "everything paid out");
    }
}
