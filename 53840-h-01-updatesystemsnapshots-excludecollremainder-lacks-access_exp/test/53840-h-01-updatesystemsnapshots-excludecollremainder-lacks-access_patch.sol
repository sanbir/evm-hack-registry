// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// updateSystemSnapshots_excludeCollRemainder requires msg.sender == liquidationOperations,
// as Apollon's later TroveManager does with its operations-caller helper. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/53840-h-01-updatesystemsnapshots-excludecollremainder-lacks-access.sol";

// Patch verification for finding 53840 (Apollon H-01, ungated snapshot update).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53840-h-01-updatesystemsnapshots-excludecollremainder-lacks-access_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53840PatchTest is Test {
    /// Same attack, patched manager: the stranger's exclude reverts, so the snapshot
    /// stays 100, no inflated stake is opened, and the 1100 reward pot is untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        TroveManager mgr = e.mgr();
        MockERC20 reward = e.reward();

        vm.expectRevert(bytes("not liquidation"));
        e.run();

        assertEq(mgr.totalCollateralSnapshot(), 100 ether, "snapshot collateral unchanged");
        assertEq(mgr.totalStakesSnapshot(), 100 ether, "snapshot stakes unchanged");
        assertEq(mgr.totalStakes(), 100 ether, "no inflated stake opened");
        assertEq(mgr.activeCollateral(), 100 ether, "active collateral unchanged");
        assertEq(mgr.stakes(address(e)), 0, "stranger has no stake");
        assertEq(reward.balanceOf(address(e)), 0, "stranger paid nothing");
        assertEq(reward.balanceOf(address(mgr)), 1100 ether, "reward pot intact");
        assertEq(e.paid(), 0, "run rolled back");
        assertEq(e.snapshotColl(), 0, "run rolled back");
    }

    /// LiquidationOperations can still exclude a remainder, and with the snapshot
    /// left alone a 10 collateral trove is staked at 10 and paid the fair share.
    function test_patched_liquidationCanUpdateSnapshotsAndFairStakePays() public {
        MockERC20 reward = new MockERC20();
        address liq = address(0x1111);
        TroveManager mgr = new TroveManager(reward, address(0xC011), liq, false);
        reward.mint(address(mgr), 1100 ether);

        TroveManager.CollRem[] memory rows = new TroveManager.CollRem[](1);
        rows[0] = TroveManager.CollRem({collateral: address(0xC011), remainder: 0});

        vm.prank(address(this));
        vm.expectRevert(bytes("not liquidation"));
        mgr.updateSystemSnapshots_excludeCollRemainder(rows);

        vm.prank(liq);
        mgr.updateSystemSnapshots_excludeCollRemainder(rows);
        assertEq(mgr.totalCollateralSnapshot(), 100 ether, "zero remainder leaves collateral");
        assertEq(mgr.totalStakesSnapshot(), 100 ether, "stakes snapshot refreshed");

        uint256 stake = mgr.openTrove(10 ether);
        assertEq(stake, 10 ether, "fair stake");
        assertEq(mgr.stakes(address(this)), 10 ether, "opener recorded");
        assertEq(mgr.totalStakes(), 110 ether, "total stakes");

        mgr.fund(1100 ether);
        uint256 payout = mgr.claim();
        assertEq(payout, 100 ether, "fair share of 1100 on a 110 stake system");
        assertEq(reward.balanceOf(address(this)), 100 ether, "opener received 100");
        assertEq(reward.balanceOf(address(mgr)), 1000 ether, "rest of the pot remains");
    }
}
