// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardsDistributor stores the
// index as a uint256 and updateIndex no longer has the uint104 `require`, as Cod3x shipped
// (RewardData.index widened to uint256, the "Index overflow" check removed). Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/49176-index-can-reach-typeuint104max-when-asset-totalsupply-is-dus.sol";

// Patch verification for finding 49176 (dust totalSupply drives the uint104 index past its
// max and the claim reverts). The control (the claim reverts and 1000 DAI stays stuck on the
// original code) is the PoC's own test,
// test/49176-index-can-reach-typeuint104max-when-asset-totalsupply-is-dus_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49176PatchTest is Test {
    uint256 internal constant LOCKED = 1000 ether;
    uint256 internal constant CONTROL_PAY = 30_000_000_000_000; // 3e13
    uint256 internal constant DUST_INDEX = 30_000_000_000_000_000_000_000_000_000_000; // 3e31

    /// Same run, patched distributor: the dust claim no longer reverts, it pays the claimant,
    /// so the exploit's "the claim must revert" branch fails with "dust claim paid" and
    /// nothing is left stuck behind a reverting claim.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 reward = e.reward();
        RewardsDistributor dust = e.dust();

        vm.expectRevert(bytes("dust claim paid"));
        e.run();

        // The run was rolled back: nothing moved into the dust distributor.
        assertEq(reward.balanceOf(address(dust)), 0, "run rolled back");
        assertEq(reward.balanceOf(address(e)), LOCKED + CONTROL_PAY, "claimant keeps its tokens");

        // The state the exploit builds (1000 DAI funded into the supply-1 distributor) can now
        // be claimed: the index goes to 3e31 (above uint104 max) and the holder of the whole
        // supply is paid its 3e13, the same as a holder of a 1e18 supply.
        reward.mint(address(dust), LOCKED);
        assertGt(dust.previewIndex(), uint256(type(uint104).max), "index above uint104 max");
        uint256 paid = dust.claim(address(e));
        assertEq(paid, CONTROL_PAY, "dust claim pays 3e13");
        assertEq(reward.balanceOf(address(e)), LOCKED + 2 * CONTROL_PAY, "claimant received it");
        assertEq(reward.balanceOf(address(dust)), LOCKED - CONTROL_PAY, "only the emitted amount left");
        assertEq(dust.currentIndex(), DUST_INDEX, "index 3e31");
        assertEq(dust.rewardConfigIndex(), DUST_INDEX, "stored index not truncated");
        emit log_named_uint("dust index", dust.currentIndex());
        emit log_named_uint("uint104 max", uint256(type(uint104).max));
        emit log_named_uint("dust claim paid", paid);
    }

    /// The patched distributor still accrues and pays correctly: a 1e18 supply pays 3e13 for
    /// the one second of emission, the stored index equals the computed one, and a second
    /// claim after the distribution end pays nothing more (no double pay).
    function test_patched_claimStillPaysOnce() public {
        MockERC20 reward = new MockERC20();
        RewardsDistributor healthy = new RewardsDistributor(reward, 1 ether, 1 ether);
        reward.mint(address(healthy), LOCKED);

        assertEq(healthy.previewIndex(), CONTROL_PAY, "index advances by 3e13");
        uint256 paid = healthy.claim(address(this));
        assertEq(paid, CONTROL_PAY, "1e18 holder paid 3e13");
        assertEq(reward.balanceOf(address(this)), CONTROL_PAY, "received");
        assertEq(healthy.rewardConfigIndex(), CONTROL_PAY, "stored index");
        assertEq(healthy.userIndex(address(this)), CONTROL_PAY, "user index synced");

        vm.warp(block.timestamp + 100);
        uint256 again = healthy.claim(address(this));
        assertEq(again, 0, "distribution ended: nothing more");
        assertEq(reward.balanceOf(address(healthy)), LOCKED - CONTROL_PAY, "distributor balance");

        // A holder with half of a dust supply of 2 gets half of the emission.
        RewardsDistributor dust2 = new RewardsDistributor(reward, 2, 1);
        reward.mint(address(dust2), LOCKED);
        uint256 half = dust2.claim(address(this));
        assertEq(half, CONTROL_PAY / 2, "pro-rata on dust supply");
    }
}
