// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingKo._claimReward no
// longer carries updateReward; fullyClaimReward runs it once for the whole claim.
// Everything else is byte-for-byte the vulnerable file, including StakingKoFixed (the
// PoC's control) and the Exploit with the run it performs.
import "../patch/src/test/49514-h-02-users-might-not-be-able-to-fully-claim-shieldify-none-b.sol";

// Patch verification for finding 49514 (Beraji KO nested updateReward blocks a full claim).
// The control (the nested claim pays 0 on the original code) is the PoC's own test,
// test/49514-h-02-users-might-not-be-able-to-fully-claim-shieldify-none-b_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49514PatchTest is Test {
    uint256 internal constant FAIR = 1600 ether;
    uint256 internal constant GAS_BUDGET = 250_000;

    /// Same run, patched StakingKo: the full claim finishes inside the 250000 gas stipend and
    /// pays the fair 1600, so the exploit's check that the nested claim paid less reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken reward = e.reward();
        StakingKo staking = e.staking();

        vm.expectRevert(bytes("nested claim paid the fair amount"));
        e.run();

        // The same steps the run performs, outside the reverted run: fund 1600, claim with
        // the same 250000 gas stipend from a user.
        address user = makeAddr("user");
        reward.mint(address(staking), FAIR);
        uint256 gasBefore = gasleft();
        vm.prank(user);
        staking.fullyClaimReward{gas: GAS_BUDGET}();
        uint256 used = gasBefore - gasleft();

        assertEq(staking.paid(), FAIR, "patched claim pays the fair 1600");
        assertEq(reward.balanceOf(user), FAIR, "user received 1600");
        assertEq(reward.balanceOf(address(staking)), 0, "nothing left stuck");
        for (uint256 i; i < 4; i++) {
            for (uint256 j; j < 4; j++) {
                assertEq(staking.owed(i, j), 0, "every cell settled");
            }
        }
        console2.log("patched full claim gas (incl. call overhead)", used);
    }

    /// The patched claim still runs updateReward, exactly once per call (16 hash steps, not
    /// 16 + 16 * 16), and a second claim with nothing owed pays nothing and moves no tokens.
    function test_patched_updateRewardRunsOncePerClaim() public {
        RewardToken reward = new RewardToken();
        StakingKo staking = new StakingKo(address(reward));
        reward.mint(address(staking), FAIR);

        // Expected scratch after exactly one updateReward pass over the 4 x 4 cells.
        uint256 expected = 0;
        for (uint256 i; i < 4; i++) {
            for (uint256 j; j < 4; j++) {
                expected = uint256(keccak256(abi.encode(expected, i, j)));
            }
        }

        address user = makeAddr("user");
        vm.prank(user);
        staking.fullyClaimReward();
        assertEq(staking.scratch(), expected, "updateReward ran once");
        assertEq(staking.paid(), FAIR, "paid 1600");
        assertEq(reward.balanceOf(user), FAIR, "user got 1600");

        // Claiming again: one more updateReward pass, nothing owed, nothing paid.
        uint256 expected2 = expected;
        for (uint256 i; i < 4; i++) {
            for (uint256 j; j < 4; j++) {
                expected2 = uint256(keccak256(abi.encode(expected2, i, j)));
            }
        }
        vm.prank(user);
        staking.fullyClaimReward();
        assertEq(staking.scratch(), expected2, "second claim: one more pass");
        assertEq(staking.paid(), FAIR, "no double pay");
        assertEq(reward.balanceOf(user), FAIR, "user balance unchanged");
    }

    /// The patched StakingKo now behaves like the PoC's flat control under the same stipend.
    function test_patched_sameBudgetAsControl() public {
        RewardToken reward = new RewardToken();
        StakingKo patched = new StakingKo(address(reward));
        StakingKoFixed control = new StakingKoFixed(address(reward));
        reward.mint(address(patched), FAIR);
        reward.mint(address(control), FAIR);

        (bool patchedOk,) = address(patched).call{gas: GAS_BUDGET}(abi.encodeWithSignature("fullyClaimReward()"));
        (bool controlOk,) = address(control).call{gas: GAS_BUDGET}(abi.encodeWithSignature("fullyClaimReward()"));

        assertTrue(patchedOk, "patched claim finishes");
        assertTrue(controlOk, "control claim finishes");
        assertEq(patched.paid(), FAIR, "patched paid");
        assertEq(control.paid(), FAIR, "control paid");
        assertEq(reward.balanceOf(address(this)), 2 * FAIR, "both claims paid in full");
    }
}
