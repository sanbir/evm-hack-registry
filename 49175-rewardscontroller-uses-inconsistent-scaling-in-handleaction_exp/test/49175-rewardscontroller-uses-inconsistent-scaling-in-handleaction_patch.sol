// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): in the minipool branch of
// RewardsController.handleAction, totalSupplyAsset is read with totalSupply(assetID)
// instead of scaledTotalSupply(assetID), as Cod3x shipped in commit 92f8ffaf.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/49175-rewardscontroller-uses-inconsistent-scaling-in-handleaction.sol";

// Patch verification for finding 49175 (handleAction subtracts across two scales).
// The control (the withdraw reverts and 100e18 stays stuck on the original code) is the
// PoC's own test, test/49175-rewardscontroller-uses-inconsistent-scaling-in-handleaction_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49175PatchTest is Test {
    /// Same run, patched controller: handleAction computes 105e18 - 100e18 = 5e18, the
    /// withdraw completes, so the run's check that the withdraw reverted fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AwethToken token = e.token();
        Aweth market = e.market();
        RewardsController rewards = e.rewards();
        ATokenErc6909 mini = e.mini();

        vm.expectRevert(bytes("withdraw reverted"));
        e.run();

        // Replay the run's steps one by one to show the harm is gone: the withdraw pays out.
        rewards.markMini(address(mini));
        market.wire(rewards, address(mini));
        token.mint(address(market), 100 ether);
        assertEq(mini.scaledTotalSupply(1), 95.2 ether, "scaled supply still 95.2e18");

        market.withdraw();

        assertEq(token.balanceOf(address(this)), 100 ether, "withdraw paid 100e18");
        assertEq(token.balanceOf(address(market)), 0, "nothing stuck in the market");
        assertEq(rewards.lastReportedDiff(address(market), address(mini)), 5 ether, "diff 105e18 - 100e18");
        assertEq(rewards.totalDiff(address(market)), 5 ether, "totalDiff");
        console2.log("patched diff");
        console2.log(rewards.lastReportedDiff(address(market), address(mini)));
    }

    /// The patched controller still tracks the minipool difference across repeated actions:
    /// totalDiff replaces the last reported diff instead of adding it twice, and non-minipool
    /// users are not touched.
    function test_patched_handleActionTracksDiff() public {
        ATokenErc6909 mini = new ATokenErc6909();
        RewardsController rewards = new RewardsController();
        rewards.markMini(address(mini));

        // msg.sender is this test, which must expose WRAPPER_ADDRESS like an aToken.
        rewards.handleAction(address(mini), 0, 100 ether);
        assertEq(rewards.lastReportedDiff(address(this), address(mini)), 5 ether, "105 - 100");
        assertEq(rewards.totalDiff(address(this)), 5 ether, "first report");

        rewards.handleAction(address(mini), 0, 60 ether);
        assertEq(rewards.lastReportedDiff(address(this), address(mini)), 45 ether, "105 - 60");
        assertEq(rewards.totalDiff(address(this)), 45 ether, "old diff replaced, not added");

        // A regular user takes no minipool branch.
        rewards.handleAction(address(0xA11CE), 0, 1_000 ether);
        assertEq(rewards.totalDiff(address(this)), 45 ether, "unchanged for regular users");
    }

    function WRAPPER_ADDRESS() external view returns (address) {
        return address(this);
    }
}
