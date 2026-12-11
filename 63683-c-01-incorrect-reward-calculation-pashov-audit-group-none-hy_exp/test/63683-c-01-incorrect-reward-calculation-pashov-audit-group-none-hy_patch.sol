// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NFTStaking._unstakeNFTs
// calls `_claimRewards(_sender)` instead of `claimRewards()`, as Pashov Audit Group
// recommends for HYBUX [C-01]. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the router unstake it runs.
import "../patch/src/test/63683-c-01-incorrect-reward-calculation-pashov-audit-group-none-hy.sol";

// Patch verification for finding 63683 (HYBUX C-01: router unstake pays the router).
// The control (Alice forfeits her reward on the original code) is the PoC's own test,
// test/63683-c-01-incorrect-reward-calculation-pashov-audit-group-none-hy_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63683PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ALICE = 0x000000000000000000000000000000000000a11c;
    address internal constant BOB = 0x000000000000000000000000000000000000b0b0;

    uint256 internal constant TOKEN_ID = 42;
    uint256 internal constant ACCRUED = 1000 ether;

    function _deploy()
        internal
        returns (MockRewardToken reward, MockERC721 nft, NFTStaking staking, StakingRouter router)
    {
        reward = new MockRewardToken("HYBUX Reward", "HYBUX");
        nft = new MockERC721();
        staking = new NFTStaking(address(reward), address(nft));
        router = new StakingRouter(address(staking));
        staking.setStakingRouter(address(router));
    }

    function _ids(uint256 id) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](1);
        ids[0] = id;
    }

    /// Same run, patched staking: Alice's 1000 HYBUX is paid to Alice, so the Exploit's
    /// own check that she was paid nothing reverts and no forfeiture is recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockRewardToken marker = MockRewardToken(e.markerAddr());

        vm.expectRevert(bytes("alice unexpectedly paid"));
        e.run();

        assertEq(marker.balanceOf(SINK), 0, "no forfeited HYBUX recorded at SINK");
        assertEq(marker.totalSupply(), 0, "no marker minted");

        // The same unstake, replayed step by step without the Exploit's assertions.
        (MockRewardToken reward, MockERC721 nft, NFTStaking staking, StakingRouter router) = _deploy();
        nft.mint(address(staking), TOKEN_ID);
        staking.seedPosition(ALICE, _ids(TOKEN_ID), ACCRUED);
        reward.mint(address(staking), ACCRUED);

        router.unstakeNFTs(ALICE, _ids(TOKEN_ID));

        emit log_named_decimal_uint("Alice HYBUX after router unstake (patched)", reward.balanceOf(ALICE), 18);
        assertEq(reward.balanceOf(ALICE), ACCRUED, "Alice receives her full 1000 HYBUX");
        assertEq(reward.balanceOf(address(router)), 0, "router receives nothing");
        assertEq(reward.balanceOf(address(staking)), 0, "reward pool paid out");
        assertEq(staking.rewards(ALICE), 0, "accrual settled, not wiped");
        assertEq(staking.stakedCount(ALICE), 0, "position cleared");
        assertEq(nft.ownerOf(TOKEN_ID), ALICE, "NFT returned to Alice");
    }

    /// Direct claims still pay the caller, a router unstake settles only the named
    /// user, an unstake with nothing accrued still returns the NFT, and only the
    /// router may call unstakeNFTsRouter.
    function test_patched_claimAndRouterUnstakeStillWork() public {
        (MockRewardToken reward, MockERC721 nft, NFTStaking staking, StakingRouter router) = _deploy();
        nft.mint(address(staking), 1);
        nft.mint(address(staking), 2);
        staking.seedPosition(ALICE, _ids(1), 300 ether);
        staking.seedPosition(BOB, _ids(2), 700 ether);
        reward.mint(address(staking), 1000 ether);

        // Direct claim: claimRewards() still pays msg.sender.
        vm.prank(ALICE);
        staking.claimRewards();
        assertEq(reward.balanceOf(ALICE), 300 ether, "direct claim pays Alice");
        assertEq(staking.rewards(ALICE), 0, "Alice's accrual settled");
        assertEq(staking.stakedCount(ALICE), 1, "direct claim keeps the stake");

        // Router unstake for Bob pays Bob only; Alice's state is untouched.
        router.unstakeNFTs(BOB, _ids(2));
        assertEq(reward.balanceOf(BOB), 700 ether, "router unstake pays Bob");
        assertEq(reward.balanceOf(ALICE), 300 ether, "Alice unchanged");
        assertEq(reward.balanceOf(address(router)), 0, "router holds nothing");
        assertEq(nft.ownerOf(2), BOB, "Bob's NFT returned");
        assertEq(staking.stakedCount(BOB), 0, "Bob's position cleared");

        // Alice unstakes through the router with nothing left to claim: NFT returned, no transfer.
        router.unstakeNFTs(ALICE, _ids(1));
        assertEq(nft.ownerOf(1), ALICE, "Alice's NFT returned");
        assertEq(reward.balanceOf(ALICE), 300 ether, "no double payment");
        assertEq(reward.balanceOf(address(staking)), 0, "pool fully and exactly paid out");

        // The router gate is unchanged.
        vm.expectRevert(bytes("Only router"));
        staking.unstakeNFTsRouter(ALICE, _ids(1));
    }
}
