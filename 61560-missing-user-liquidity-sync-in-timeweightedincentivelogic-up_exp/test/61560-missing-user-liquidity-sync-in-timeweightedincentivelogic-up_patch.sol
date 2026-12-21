// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Logic._updateAllUserState
// copies manager user liquidity on first sight, the sync Paladin added to
// TimeWeightedIncentiveLogic. Everything else is byte-for-byte the vulnerable file,
// including the Exploit, LogicFixed, and the run it performs.
import "../patch/src/test/61560-missing-user-liquidity-sync-in-timeweightedincentivelogic-up.sol";

// Patch verification for finding 61560 (TimeWeightedIncentiveLogic never syncs user liquidity).
// The control (the claim pays 0 on the original code) is the PoC's own test,
// test/61560-missing-user-liquidity-sync-in-timeweightedincentivelogic-up_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61560PatchTest is Test {
    /// Same attack, patched Logic: claim copies the 100 liquidity and pays 1000 RWD,
    /// so the exploit's require(userOnLogic == 0) reverts and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Logic logic = e.logic();
        Token reward = e.reward();

        vm.expectRevert(bytes("user liquidity was synced"));
        e.run();

        // The run was rolled back: nothing deposited, nothing paid, nothing stuck.
        assertEq(reward.balanceOf(address(logic)), 0, "logic holds no RWD");
        assertEq(reward.balanceOf(address(e)), 0, "staker holds no RWD");
        assertEq(e.paid(), 0, "paid rolled back");
        assertEq(e.manager().totalLiquidity(), 0, "liquidity add rolled back");
        assertEq(logic.userLiquidity(address(e)), 0, "user cache rolled back");
    }

    /// An honest staker who never calls syncUser still receives the fair 1000 RWD.
    function test_patched_claimPaysFairAmountWithoutManualSync() public {
        Token reward = new Token("Reward", "RWD", 18);
        Manager manager = new Manager();
        Logic logic = new Logic(reward, manager);

        manager.addLiquidity(address(this), 100 ether);
        reward.mint(address(this), 1000 ether);
        reward.approve(address(logic), 1000 ether);
        logic.depositRewards(1000 ether, 1000);
        logic.advance(1000);

        assertEq(logic.userLiquidity(address(this)), 0, "cache still empty before claim");
        uint256 paid = logic.claim();
        assertEq(paid, 1000 ether, "claim pays the fair amount");
        assertEq(logic.userLiquidity(address(this)), 100 ether, "claim synced user liquidity");
        assertTrue(logic.userLiquiditySynced(address(this)), "synced flag set");
        assertEq(reward.balanceOf(address(this)), 1000 ether, "staker received N");
        assertEq(reward.balanceOf(address(logic)), 0, "nothing stuck");

        uint256 paidAgain = logic.claim();
        assertEq(paidAgain, 0, "second claim pays nothing extra");
        assertEq(reward.balanceOf(address(logic)), 0, "logic still empty");
    }
}
