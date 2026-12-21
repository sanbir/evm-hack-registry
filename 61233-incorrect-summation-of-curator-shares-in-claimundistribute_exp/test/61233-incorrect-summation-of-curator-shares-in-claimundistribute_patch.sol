// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Rewards counts each
// curator's epoch shares once in claimUndistributedRewards. Everything else is
// byte-for-byte the vulnerable file, including RewardsFixed and Exploit.
import "../patch/src/test/61233-incorrect-summation-of-curator-shares-in-claimundistribute.sol";

// Patch verification for finding 61233 (curator shares summed once per owned vault).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61233-incorrect-summation-of-curator-shares-in-claimundistribute_exp.sol.
//
// Run offline: forge test --offline -vv
contract IncorrectCuratorShareSummationPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant OPERATOR = 0x0000000000000000000000000000000000000a11;
    address internal constant CURATOR = 0x0000000000000000000000000000000000000C0C;
    address internal constant CURATOR_B = 0x0000000000000000000000000000000000000c0D;
    address internal constant DISTRIBUTOR = 0x00000000000000000000000000000000000D1517;

    uint48 internal constant EPOCH = 1;
    uint256 internal constant TOTAL_REWARDS = 100_000 ether;

    /// Same attack, patched Rewards: the two-vault curator is counted once, so the
    /// distributor claims 40,000 and nothing is stranded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        assertEq(e.buggyClaimed(), 40_000 ether, "patched claim is the full undistributed 40%");
        assertEq(e.correctClaimed(), 40_000 ether, "correct undistributed");
        assertEq(e.strandedDeficit(), 0, "no stranded deficit");

        MiniToken marker = MiniToken(e.markerAddr());
        assertEq(marker.balanceOf(SINK), 0, "marker records no stranded amount");

        MiniToken reward = MiniToken(Rewards(e.rewardsAddr()).rewardsToken());
        assertEq(reward.balanceOf(DISTRIBUTOR), 40_000 ether, "distributor received full entitlement");
        assertEq(reward.balanceOf(e.rewardsAddr()), 60_000 ether, "only the distributed 60% remains");
    }

    /// Honest claim with one curator owning two vaults pays the full undistributed
    /// remainder, and two distinct curators are each counted once.
    function test_patched_claimCountsEachCuratorOnce() public {
        MiniToken reward = new MiniToken("Reward", "RWD");
        VaultTokenized v1 = new VaultTokenized(CURATOR);
        VaultTokenized v2 = new VaultTokenized(CURATOR);
        L1Middleware mw = new L1Middleware();
        VaultManager vmgr = new VaultManager();
        Rewards rewards = new Rewards(address(mw), address(vmgr), address(reward));

        address[] memory operators = new address[](1);
        operators[0] = OPERATOR;
        mw.setOperators(operators);

        address[] memory vaults = new address[](2);
        vaults[0] = address(v1);
        vaults[1] = address(v2);
        vmgr.setVaults(EPOCH, vaults);

        uint256[] memory opShares = new uint256[](1);
        opShares[0] = 1000;
        uint256[] memory vShares = new uint256[](2);
        vShares[0] = 2000;
        vShares[1] = 2000;
        address[] memory curators = new address[](1);
        curators[0] = CURATOR;
        uint256[] memory cShares = new uint256[](1);
        cShares[0] = 1000;

        rewards.setEpochData(EPOCH, TOTAL_REWARDS, operators, opShares, vaults, vShares, curators, cShares);
        reward.mint(address(rewards), TOTAL_REWARDS);

        uint256 claimed = rewards.claimUndistributedRewards(EPOCH, DISTRIBUTOR);

        assertEq(claimed, 40_000 ether, "same-curator vaults claim full undistributed");
        assertEq(reward.balanceOf(DISTRIBUTOR), 40_000 ether, "distributor received full entitlement");
        assertEq(reward.balanceOf(address(rewards)), 60_000 ether, "only the distributed 60% remains");

        // Two vaults, two curators: 1000 + 4000 + 1000 + 1000 = 7000 bp -> claim 30%.
        MiniToken reward2 = new MiniToken("Reward", "RWD");
        VaultTokenized a = new VaultTokenized(CURATOR);
        VaultTokenized b = new VaultTokenized(CURATOR_B);
        L1Middleware mw2 = new L1Middleware();
        VaultManager vmgr2 = new VaultManager();
        Rewards rewards2 = new Rewards(address(mw2), address(vmgr2), address(reward2));

        mw2.setOperators(operators);
        address[] memory vaults2 = new address[](2);
        vaults2[0] = address(a);
        vaults2[1] = address(b);
        vmgr2.setVaults(EPOCH, vaults2);

        address[] memory curators2 = new address[](2);
        curators2[0] = CURATOR;
        curators2[1] = CURATOR_B;
        uint256[] memory cShares2 = new uint256[](2);
        cShares2[0] = 1000;
        cShares2[1] = 1000;

        rewards2.setEpochData(EPOCH, TOTAL_REWARDS, operators, opShares, vaults2, vShares, curators2, cShares2);
        reward2.mint(address(rewards2), TOTAL_REWARDS);

        uint256 claimed2 = rewards2.claimUndistributedRewards(EPOCH, DISTRIBUTOR);
        assertEq(claimed2, 30_000 ether, "two distinct curators each counted once");
        assertEq(reward2.balanceOf(DISTRIBUTOR), 30_000 ether, "second claim paid 30,000");
        assertEq(reward2.balanceOf(address(rewards2)), 70_000 ether, "distributed 70% remains");
    }
}
