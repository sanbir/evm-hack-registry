// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched TalosStrategyStaked: redeem calls beforeRedeem(_tokenId, _owner)
// so flywheel.accrue records the owner before those shares are burned.
// The Exploit and its run() checks are unchanged.
import "../patch/src/test/26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet.sol";

// Patch verification for finding 26041 (beforeRedeem accrues receiver, not _owner).
// The control (rewards stranded on the original code) is the PoC's own test,
// test/26041-h-07-redeem-in-beforeredeem-is-using-the-wrong-owner-paramet_exp.sol.
//
// Run offline: forge test --offline -vv
contract MaiaBeforeRedeemOwnerPatchTest is Test {
    /// Same run, patched strategy: accrue pays the owner, so the exploit's check
    /// that the claim was 0 reverts and the redeem is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        TalosStrategyStaked strategy = exp.strategy();
        Flywheel fw = exp.flywheel();
        RewardToken rwd = exp.rwd();

        assertEq(strategy.balanceOf(address(exp)), 100 ether, "owner starts with 100 shares");
        assertEq(rwd.balanceOf(address(fw)), 100 ether, "100 RWD sits in the flywheel");

        vm.expectRevert(bytes("owner lost rewards - never accrued before burn"));
        exp.run();

        assertEq(strategy.balanceOf(address(exp)), 100 ether, "shares not burned");
        assertEq(exp.ownerClaimed(), 0, "claim inside run was reverted");
        assertEq(exp.ownerSharesAfter(), 0, "run storage was reverted");
        assertEq(rwd.balanceOf(address(fw)), 100 ether, "yield still in the flywheel");
        assertEq(rwd.balanceOf(address(exp)), 0, "owner has not been paid yet");

        uint256 claimed = fw.claim(address(exp));
        assertEq(claimed, 100 ether, "owner can still take the yield");
        assertEq(rwd.balanceOf(address(exp)), 100 ether, "owner received 100 RWD");
        assertEq(rwd.balanceOf(address(fw)), 0, "nothing stranded");
        emit log_named_uint("patched claim after reverted run", claimed);
    }

    /// An honest redeem that pays a different receiver still accrues the owner.
    /// A later partial redeem leaves the remaining shares earning.
    function test_patched_redeemToOtherReceiverPaysOwner() public {
        RewardToken rwd = new RewardToken();
        RewardToken und = new RewardToken();
        Flywheel fw = new Flywheel(rwd);
        TalosStrategyStaked s = new TalosStrategyStaked(fw, und);
        address owner = address(0xA11CE);
        address receiver = address(0xBEEF);

        s.mintShares(owner, 100 ether);
        fw.notifyRewards(100 ether);

        vm.prank(owner);
        (uint256 amount0, uint256 amount1) = s.redeem(100 ether, 0, 0, receiver, owner);
        assertEq(amount0, 100 ether, "underlying out");
        assertEq(amount1, 0, "no second asset");
        assertEq(und.balanceOf(receiver), 100 ether, "receiver got the position");
        assertEq(und.balanceOf(owner), 0, "owner did not receive the underlying");
        assertEq(s.balanceOf(owner), 0, "owner shares burned");
        assertEq(rwd.balanceOf(receiver), 0, "receiver was not accrued");

        uint256 claimed = fw.claim(owner);
        assertEq(claimed, 100 ether, "owner accrued before the burn");
        assertEq(rwd.balanceOf(owner), 100 ether, "owner paid 100 RWD");
        assertEq(rwd.balanceOf(address(fw)), 0, "flywheel empty");
        emit log_named_uint("full redeem owner claim", claimed);

        // Remaining shares keep earning. A 40-share redeem to another receiver
        // accrues the whole pending yield, then only those 40 shares are burned.
        RewardToken rwd2 = new RewardToken();
        RewardToken und2 = new RewardToken();
        Flywheel fw2 = new Flywheel(rwd2);
        TalosStrategyStaked s2 = new TalosStrategyStaked(fw2, und2);
        s2.mintShares(owner, 100 ether);
        fw2.notifyRewards(100 ether);

        vm.prank(owner);
        (uint256 partial0,) = s2.redeem(40 ether, 0, 0, receiver, owner);
        assertEq(partial0, 40 ether, "partial underlying");
        assertEq(und2.balanceOf(receiver), 40 ether, "receiver got 40");
        assertEq(s2.balanceOf(owner), 60 ether, "60 shares remain");
        assertEq(fw2.claim(owner), 100 ether, "full pending yield paid on the partial redeem");
        assertEq(rwd2.balanceOf(address(fw2)), 0, "first yield not stranded");

        fw2.notifyRewards(60 ether);
        assertEq(fw2.claim(owner), 60 ether, "remaining 60 shares earn the next 60 RWD");
        assertEq(rwd2.balanceOf(owner), 160 ether, "100 then 60");
        assertEq(s2.balanceOf(owner), 60 ether, "unredeemed shares stay");
        emit log_named_uint("partial then later claim", 60 ether);
    }
}
