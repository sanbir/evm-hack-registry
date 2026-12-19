// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NFTRewards.liquidate
// checkpoints earned into rewards, then removes the position from totalBalance
// and zeroes _balances, the same update _handleSupplies does on supply.
// Everything else is the vulnerable file, including Exploit and NFTRewardsFixed.
import "../patch/src/test/41818-h-8-liquidated-positions-will-still-accrue-rewards-after-bei.sol";

// Patch verification for finding 41818 (a liquidated NFT keeps its reward weight).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/41818-h-8-liquidated-positions-will-still-accrue-rewards-after-bei_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41818PatchTest is Test {
    bytes32 internal constant ASSET = keccak256("TOKEN_A");

    /// Same run, patched distributor: liquidate clears the reward balance, so the
    /// run's check that the balance is still 100 reverts and nothing is paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken reward = e.reward();
        NFTRewards distributor = e.distributor();

        vm.expectRevert(bytes("stale"));
        e.run();

        assertEq(reward.balanceOf(address(e)), 0, "exploit holds nothing");
        assertEq(reward.totalSupply(), 0, "no rewards left minted");
        assertEq(e.claimed(), 0, "claim rolled back");
        assertEq(distributor.collateral(1), 0, "no position left behind");
        assertEq(distributor._balances(1, ASSET), 0, "no stale weight");
        assertEq(distributor.totalBalance(ASSET), 0, "index empty after revert");

        distributor.supply(1, ASSET, 100 ether);
        distributor.supply(2, ASSET, 100 ether);
        distributor.liquidate(1, ASSET);
        assertEq(distributor.collateral(1), 0, "collateral wiped");
        assertEq(distributor._balances(1, ASSET), 0, "balance cleared");
        assertEq(distributor.totalBalance(ASSET), 100 ether, "wiped weight left the index");
        distributor.notifyRewardAmount(ASSET, 10 ether);
        uint256 alice = distributor.getReward(1, ASSET, address(this));
        uint256 bob = distributor.getReward(2, ASSET, address(this));
        assertEq(alice, 0, "liquidated id paid 0");
        assertEq(bob, 10 ether, "survivor paid all 10");
        assertEq(reward.balanceOf(address(this)), 10 ether, "only the survivor");
        assertEq(reward.balanceOf(address(e)), 0, "exploit still holds nothing");
        console2.log("patched alice");
        console2.log(alice);
        console2.log("patched bob");
        console2.log(bob);
    }

    /// An open position still earns its share. Rewards accrued before liquidation
    /// stay claimable; a later distribution does not accrue on the wiped balance.
    function test_patched_openPositionsAndSettledRewardsStillClaim() public {
        RewardToken reward = new RewardToken();
        NFTRewards distributor = new NFTRewards(reward);
        distributor.supply(1, ASSET, 100 ether);
        distributor.supply(2, ASSET, 100 ether);
        distributor.notifyRewardAmount(ASSET, 10 ether);
        assertEq(distributor.earned(1, ASSET), 5 ether, "alice half");
        assertEq(distributor.earned(2, ASSET), 5 ether, "bob half");
        assertEq(distributor.getReward(1, ASSET, address(this)), 5 ether, "alice claims 5");
        assertEq(distributor.getReward(2, ASSET, address(this)), 5 ether, "bob claims 5");
        assertEq(reward.balanceOf(address(this)), 10 ether, "full distribution paid");

        RewardToken reward2 = new RewardToken();
        NFTRewards distributor2 = new NFTRewards(reward2);
        distributor2.supply(1, ASSET, 100 ether);
        distributor2.supply(2, ASSET, 100 ether);
        distributor2.notifyRewardAmount(ASSET, 10 ether);
        distributor2.liquidate(1, ASSET);
        assertEq(distributor2.earned(1, ASSET), 5 ether, "pre-liquidation rewards kept");
        assertEq(distributor2._balances(1, ASSET), 0, "weight cleared");
        assertEq(distributor2.collateral(1), 0, "collateral wiped");
        distributor2.notifyRewardAmount(ASSET, 10 ether);
        assertEq(distributor2.earned(1, ASSET), 5 ether, "no new accrual");
        assertEq(distributor2.earned(2, ASSET), 15 ether, "survivor gets the rest");
        uint256 alice = distributor2.getReward(1, ASSET, address(this));
        uint256 bob = distributor2.getReward(2, ASSET, address(this));
        assertEq(alice, 5 ether, "alice claims only the settled 5");
        assertEq(bob, 15 ether, "bob 5 plus the next 10");
        assertEq(reward2.balanceOf(address(this)), 20 ether, "both distributions paid");
        console2.log("settled alice");
        console2.log(alice);
        console2.log("settled bob");
        console2.log(bob);
    }
}
