// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateEffectiveBalance
// returns the current total for the zero address, and newTotalEffectiveSupply is
// total + newEffectiveBalance - oldEffectiveBalance, as the deployed
// ResolvStakingCheckpoints library does. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/56917-checkpoint-resets-totaleffectivesupply-mixbytes-none-resolv.sol";

// Patch verification for finding 56917 (checkpoint of the zero address zeroes
// totalEffectiveSupply). The control (the attack succeeds on the original code)
// is the PoC's own test, test/56917-checkpoint-resets-totaleffectivesupply-mixbytes-none-resolv_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56917PatchTest is Test {
    uint256 internal constant STAKE = 1_000e18;

    /// Same run, patched staking: checkpoint(address(0)) keeps the supply, Alice's
    /// checkpoint succeeds, so the exploit's require(aliceOk == false) reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ResolvStaking staking = e.staking();
        RewardToken token = e.token();

        vm.expectRevert(bytes("withdraw checkpoint should revert"));
        e.run();

        // run() rolled back: seed and mint never stuck, supply was never zeroed.
        assertEq(staking.totalEffectiveSupply(), 0, "run rolled back");
        assertEq(token.balanceOf(address(staking)), 0, "mint rolled back");

        // Replay the same staking calls the exploit makes, without its bug checks.
        staking.seed(e.alice(), STAKE, 0);
        token.mint(address(staking), STAKE);
        staking.updateCheckpoint(address(0));
        assertEq(staking.totalEffectiveSupply(), STAKE, "supply kept");
        assertEq(staking.trueEffectiveSum(), STAKE, "true supply");
        staking.updateCheckpoint(e.alice());
        (, , uint256 claimable) = staking.users(e.alice());
        assertEq(claimable, STAKE, "alice credited 1000");
        assertEq(staking.fairClaim(e.alice()), STAKE, "fair 1000");
        console2.log("patched totalEffectiveSupply", staking.totalEffectiveSupply());
        console2.log("patched alice claimable", claimable);
    }

    /// Honest checkpoint still works: a zero-address checkpoint leaves the supply,
    /// a later user checkpoint credits the window, and a stake delta updates both.
    function test_patched_checkpointKeepsSupplyAndCredits() public {
        RewardToken token = new RewardToken();
        ResolvStaking staking = new ResolvStaking(token, STAKE);
        address alice = address(0xA11CE);

        staking.seed(alice, STAKE, 0);
        token.mint(address(staking), STAKE);
        staking.updateCheckpoint(address(0));
        assertEq(staking.totalEffectiveSupply(), STAKE, "zero-address checkpoint keeps supply");

        staking.updateCheckpoint(alice);
        (, , uint256 claimable) = staking.users(alice);
        assertEq(claimable, STAKE, "window credited");
        assertEq(staking.totalEffectiveSupply(), STAKE, "supply after alice");

        staking.checkpoint(alice, 100e18);
        (uint256 effective,,) = staking.users(alice);
        assertEq(effective, STAKE + 100e18, "effective after deposit delta");
        assertEq(staking.staked(alice), STAKE + 100e18, "staked after deposit delta");
        assertEq(staking.totalEffectiveSupply(), STAKE + 100e18, "supply after deposit delta");
        assertEq(staking.trueEffectiveSum(), STAKE + 100e18, "true sum after deposit delta");

        staking.checkpoint(alice, -100e18);
        (effective,,) = staking.users(alice);
        assertEq(effective, STAKE, "effective after withdraw delta");
        assertEq(staking.totalEffectiveSupply(), STAKE, "supply after withdraw delta");
        assertEq(staking.trueEffectiveSum(), STAKE, "true sum after withdraw delta");
    }
}
