// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ZLRewardsController gains
// handleAction(user, totalSupply, userBalance), the Aave hook ZeroLend's aTokens call,
// guarded like handleActionAfter and accruing through the same _handleActionAfterForToken.
// Everything else is byte-for-byte the vulnerable file, including the aToken, the Exploit
// and the run it performs.
import "../patch/src/test/40817-zlrewardscontroller-contract-is-incompatible-with-zerolend-s.sol";

// Patch verification for AuditVault finding 40817 (ZLRewardsController has no handleAction).
// The control (the hook reverts and claim pays 0 on the original code) is the PoC's own test,
// test/40817-zlrewardscontroller-contract-is-incompatible-with-zerolend-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40817PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000bEEF;

    /// Same run, patched controller: the aToken's handleAction call now succeeds and accrues
    /// the holder, so the exploit's check that the hook reverted fails and the run is rolled back.
    /// Nothing is left stuck in the controller.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken reward = e.reward();
        ZLRewardsController controller = e.controller();
        ZeroLendAToken aToken = e.aToken();

        vm.expectRevert(bytes("handleAction did not revert"));
        e.run();

        // Rolled back: the holder keeps its 1,000 ZERO, the controller holds none, no aToken moved.
        assertEq(reward.balanceOf(address(controller)), 0, "no ZERO stuck in the controller");
        assertEq(reward.balanceOf(address(e)), e.REWARD(), "holder keeps its 1000 ZERO");
        assertEq(aToken.balanceOf(address(e)), e.SUPPLY(), "aToken balance unchanged");
        assertFalse(e.hookReverted(), "hookReverted not recorded");
        assertEq(controller.accrued(address(e)), 0, "accrual rolled back with the run");
        assertEq(controller.deposited(), 0, "deposit rolled back with the run");
        console2.log("patched run() reverted; ZERO left in controller");
        console2.log(reward.balanceOf(address(controller)));
    }

    /// The flow the PoC shows failing, run by an honest holder on the patched code: deposit
    /// 1,000 ZERO, transfer 1 aToken (the hook accrues), claim pays all 1,000 ZERO.
    function test_patched_holderClaimsFullReward() public {
        RewardToken reward = new RewardToken();
        ZLRewardsController controller = new ZLRewardsController(reward);
        ZeroLendAToken aToken = new ZeroLendAToken(address(controller));
        controller.setRToken(address(aToken));
        aToken.seed(address(this), 100e18);
        reward.mint(address(this), 1000e18);
        reward.approve(address(controller), 1000e18);
        controller.depositRewards(1000e18);
        assertEq(reward.balanceOf(address(controller)), 1000e18, "1000 ZERO deposited");

        // The same transfer the PoC makes. It no longer reverts.
        assertTrue(aToken.transfer(SINK, 1), "transfer succeeds");
        assertEq(aToken.balanceOf(address(this)), 100e18 - 1, "aToken moved");
        assertEq(aToken.balanceOf(SINK), 1, "recipient got 1 wei of aToken");
        assertEq(controller.accrued(address(this)), 1000e18, "holder accrued its full share");
        assertEq(controller.accrued(SINK), 0, "recipient held nothing before the transfer");

        uint256 paid = controller.claim(address(this));
        assertEq(paid, 1000e18, "claim pays 1000 ZERO");
        assertEq(reward.balanceOf(address(this)), 1000e18, "holder received 1000 ZERO");
        assertEq(reward.balanceOf(address(controller)), 0, "controller paid out");
        assertEq(controller.accrued(address(this)), 0, "accrued reset after claim");
        console2.log("patched claim paid");
        console2.log(paid);
    }

    /// Two holders (60/40): one transfer accrues both sides pro rata, and the claims add up to the pot.
    function test_patched_twoHoldersAccrueProRata() public {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        RewardToken reward = new RewardToken();
        ZLRewardsController controller = new ZLRewardsController(reward);
        ZeroLendAToken aToken = new ZeroLendAToken(address(controller));
        controller.setRToken(address(aToken));
        aToken.seed(alice, 60e18);
        aToken.seed(bob, 40e18);
        reward.mint(address(this), 1000e18);
        reward.approve(address(controller), 1000e18);
        controller.depositRewards(1000e18);

        vm.prank(alice);
        aToken.transfer(bob, 10e18);

        assertEq(controller.accrued(alice), 600e18, "alice: 60% of 1000");
        assertEq(controller.accrued(bob), 400e18, "bob: 40% of 1000");
        assertEq(controller.claim(alice), 600e18, "alice claims 600");
        assertEq(controller.claim(bob), 400e18, "bob claims 400");
        assertEq(reward.balanceOf(alice) + reward.balanceOf(bob), 1000e18, "pot fully distributed");
        assertEq(reward.balanceOf(address(controller)), 0, "nothing left behind");
    }

    /// The new hook keeps the controller's guard: only registered reward-bearing tokens can accrue.
    function test_patched_handleActionStillGuarded() public {
        RewardToken reward = new RewardToken();
        ZLRewardsController controller = new ZLRewardsController(reward);
        reward.mint(address(this), 1000e18);
        reward.approve(address(controller), 1000e18);
        controller.depositRewards(1000e18);

        vm.expectRevert(ZLRewardsController.NotRTokenOrMfd.selector);
        controller.handleAction(address(this), 1, 1);
        assertEq(controller.accrued(address(this)), 0, "an unregistered caller accrues nothing");

        // handleActionAfter is unchanged and accepts the same registered tokens.
        controller.setRToken(address(this));
        controller.handleActionAfter(address(this), 50e18, 100e18);
        assertEq(controller.accrued(address(this)), 500e18, "handleActionAfter still accrues");
    }
}
