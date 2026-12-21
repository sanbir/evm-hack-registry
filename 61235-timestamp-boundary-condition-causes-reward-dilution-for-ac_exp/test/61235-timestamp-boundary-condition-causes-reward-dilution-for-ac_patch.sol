// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AvalancheL1Middleware
// treats an operator disabled at `timestamp` as inactive, the comparison Suzaku
// shipped in commit 9bbbcfc. Everything else is byte-for-byte the vulnerable file,
// including AvalancheL1MiddlewareFixed and Exploit.
import "../patch/src/test/61235-timestamp-boundary-condition-causes-reward-dilution-for-ac.sol";

// Patch verification for finding 61235 (boundary-disabled operator counted as active).
// The control (the dilution happens on the original code) is the PoC's own test,
// test/61235-timestamp-boundary-condition-causes-reward-dilution-for-ac_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61235PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ALICE = address(uint160(0xA11CE));
    address internal constant CHARLIE = address(uint160(0xC4A711E));
    address internal constant DAVE = address(uint160(0xDA7E));

    uint96 internal constant ASSET_CLASS = 1;
    uint48 internal constant EPOCH = 7;
    uint48 internal constant EPOCH_START_TS = 1000;
    uint256 internal constant STAKE = 100 ether;
    uint256 internal constant TOTAL_REWARDS = 100 ether;

    /// Same run, patched middleware: Alice is excluded, so Charlie keeps the full
    /// 100 ETH and the marker records no dilution.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        assertEq(e.totalStakeBuggy(), STAKE, "patched total stake excludes the boundary-disabled operator");
        assertEq(e.charlieRewardCorrect(), TOTAL_REWARDS, "correct reward is full");
        assertEq(e.charlieRewardBuggy(), TOTAL_REWARDS, "patched reward is undiluted");
        assertEq(e.lostReward(), 0, "no diluted reward");

        MiniToken marker = MiniToken(_computeAddr(address(e), 3));
        assertEq(marker.balanceOf(SINK), 0, "marker records no diluted reward");
    }

    /// Honest operators still enter the epoch cache: still-active, disabled after
    /// the epoch start, and enabled exactly at the epoch start. Operators disabled
    /// at or before the epoch start, and never-enabled operators, stay out.
    function test_patched_activeOperatorsStillCached() public {
        AvalancheL1Middleware middleware = new AvalancheL1Middleware();
        Rewards rewards = new Rewards();

        middleware.setEpochStartTs(EPOCH_START_TS);
        middleware.registerOperator(CHARLIE, 100, 0, STAKE); // still active
        middleware.registerOperator(DAVE, 100, EPOCH_START_TS + 1, STAKE); // disabled after epoch start
        middleware.registerOperator(ALICE, EPOCH_START_TS, 0, STAKE); // enabled at epoch start
        middleware.registerOperator(address(uint160(0xB0B)), 100, EPOCH_START_TS, STAKE); // disabled at boundary
        middleware.registerOperator(address(uint160(0xE4E)), 100, EPOCH_START_TS - 1, STAKE); // disabled earlier
        middleware.registerOperator(address(uint160(0xF00)), 0, 0, STAKE); // never enabled

        uint256 totalStake = middleware.calcAndCacheStakes(EPOCH, ASSET_CLASS);

        assertEq(totalStake, 3 * STAKE, "three honest operators counted");
        assertEq(middleware.operatorStakeCache(EPOCH, ASSET_CLASS, CHARLIE), STAKE, "still-active operator cached");
        assertEq(middleware.operatorStakeCache(EPOCH, ASSET_CLASS, DAVE), STAKE, "later-disabled operator cached");
        assertEq(middleware.operatorStakeCache(EPOCH, ASSET_CLASS, ALICE), STAKE, "enabled-at-start operator cached");
        assertEq(middleware.operatorStakeCache(EPOCH, ASSET_CLASS, address(uint160(0xB0B))), 0, "boundary-disabled operator excluded");
        assertEq(middleware.operatorStakeCache(EPOCH, ASSET_CLASS, address(uint160(0xE4E))), 0, "earlier-disabled operator excluded");
        assertEq(middleware.operatorStakeCache(EPOCH, ASSET_CLASS, address(uint160(0xF00))), 0, "never-enabled operator excluded");
        assertTrue(middleware.totalStakeCached(EPOCH, ASSET_CLASS), "epoch cache written");

        uint256 charlieReward = rewards.operatorReward(STAKE, totalStake, TOTAL_REWARDS);
        uint256 shareBps = (STAKE * 10_000) / totalStake;
        assertEq(charlieReward, (TOTAL_REWARDS * shareBps) / 10_000, "honest stake share uses the patched total");
    }

    function _computeAddr(address deployer, uint256 nonce) internal pure returns (address) {
        bytes memory data = abi.encodePacked(
            bytes1(0xd6), bytes1(0x94), deployer, bytes1(uint8(nonce))
        );
        return address(uint160(uint256(keccak256(data))));
    }
}
