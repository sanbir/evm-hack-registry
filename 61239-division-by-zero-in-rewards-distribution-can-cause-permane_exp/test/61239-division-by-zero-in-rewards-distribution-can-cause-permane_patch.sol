// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Rewards skips an
// asset class when historical totalStake is 0 (or the class share is 0), the
// change Suzaku shipped in commit 9ac7bf0. Everything else is byte-for-byte the
// vulnerable file, including RewardsFixed and Exploit.
import "../patch/src/test/61239-division-by-zero-in-rewards-distribution-can-cause-permane.sol";

// Patch verification for finding 61239 (division by zero in rewards distribution).
// The control (distribution reverts on the original code) is the PoC's own test,
// test/61239-division-by-zero-in-rewards-distribution-can-cause-permane_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61239PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant BLOCKED_EPOCH_REWARDS = 1000 ether;

    /// Same run, patched Rewards: class 4 is skipped, distribution succeeds, and
    /// the marker records no locked epoch rewards.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        assertFalse(e.distributionReverted(), "patched distribution should succeed");
        assertEq(e.lockedRewards(), 0, "no locked reward magnitude");

        MiniToken marker = e.marker();
        assertEq(marker.balanceOf(SINK), 0, "marker records no blocked epoch rewards");
        assertEq(marker.totalSupply(), 0, "no marker minted");

        Rewards rewards = Rewards(_computeAddr(address(e), 2));
        assertEq(rewards.totalShare(), 4500, "classes 1-3 still contribute 4500");
    }

    /// Honest distribution still works: classes with stake produce the same
    /// shares, a later zero-stake class is skipped, and a zero class share is skipped.
    function test_patched_distributionStillWorks() public {
        MockAvalancheL1Middleware mw = new MockAvalancheL1Middleware();
        Rewards rewards = new Rewards(mw);

        uint48 epoch = 1;
        address operator = ATTACKER;

        mw.setTotalStakeCache(epoch, 1, 200 ether);
        mw.setTotalStakeCache(epoch, 2, 200 ether);
        mw.setTotalStakeCache(epoch, 3, 200 ether);
        mw.setOperatorStake(epoch, operator, 1, 100 ether);
        mw.setOperatorStake(epoch, operator, 2, 100 ether);
        mw.setOperatorStake(epoch, operator, 3, 100 ether);
        rewards.setRewardsShareForAssetClass(1, 3000);
        rewards.setRewardsShareForAssetClass(2, 3000);
        rewards.setRewardsShareForAssetClass(3, 3000);

        uint96[] memory three = new uint96[](3);
        three[0] = 1;
        three[1] = 2;
        three[2] = 3;
        mw.setAssetClassIds(three);

        rewards.distributeRewards(epoch, operator);
        assertEq(rewards.totalShare(), 4500, "honest three-class distribution");

        uint96[] memory four = new uint96[](4);
        four[0] = 1;
        four[1] = 2;
        four[2] = 3;
        four[3] = 4;
        mw.setAssetClassIds(four);
        rewards.setRewardsShareForAssetClass(4, 1000);

        rewards.distributeRewards(epoch, operator);
        assertEq(rewards.totalShare(), 4500, "zero-stake class 4 is skipped");

        rewards.setRewardsShareForAssetClass(3, 0);
        rewards.distributeRewards(epoch, operator);
        assertEq(rewards.totalShare(), 3000, "zero-share class 3 is skipped");
    }

    function _computeAddr(address deployer, uint256 nonce) internal pure returns (address) {
        bytes memory data = abi.encodePacked(bytes1(0xd6), bytes1(0x94), deployer, bytes1(uint8(nonce)));
        return address(uint160(uint256(keccak256(data))));
    }
}
