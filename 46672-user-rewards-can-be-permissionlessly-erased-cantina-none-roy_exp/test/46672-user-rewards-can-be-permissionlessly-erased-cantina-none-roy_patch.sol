// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ERC4626i.updateUserRewards is
// internal (only the vault's own claim flow runs it) and adds to `accumulated` instead of
// overwriting it, the two properties of Royco's rewritten vault (WrappedVault
// _updateUserRewards). Everything else is byte-for-byte the vulnerable file; the Exploit
// reaches the old selector through a one-function interface.
import "../patch/src/test/46672-user-rewards-can-be-permissionlessly-erased-cantina-none-roy.sol";

// Patch verification for finding 46672 (Royco ERC4626i: user rewards can be
// permissionlessly erased). The control (the wipe succeeds on the original code) is the
// PoC's own test, test/46672-user-rewards-can-be-permissionlessly-erased-cantina-none-roy_exp.sol.
//
// Run offline: forge test --offline -vv
contract RewardWipePatchTest is Test {
    uint256 internal constant DEPOSIT = 10e18;
    uint256 internal constant DURATION = 14 days;
    uint256 internal constant INCENTIVE = 100 * DURATION;

    /// Same attack, patched vault: the third-party poke hits no function and reverts, so
    /// the victim's rewards are untouched and the victim can still claim them.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC4626i vault = e.vault();
        MockERC20 reward = e.rewardToken();
        UserHelper user = e.user();
        uint256 cid = e.campaignId();

        vm.expectRevert(bytes(""));
        e.run();

        // Nothing was erased or paid out by the attack.
        assertEq(e.claimedByUser(), 0, "run rolled back");
        assertEq(reward.balanceOf(address(vault)), INCENTIVE, "vault still holds the incentive");
        assertEq(reward.balanceOf(address(user)), 0, "nothing paid yet");

        // The victim's earned rewards are still there: a claim in the same block pays them.
        uint256 expected = (DEPOSIT * block.timestamp * 100) / 1e18; // lastUpdate = 0 at opt-in
        assertGt(expected, 0, "rewards accrued");
        uint256 claimed = user.claim(vault, cid);
        emit log_named_uint("victim claimed after the blocked attack", claimed);
        assertEq(claimed, expected, "victim paid its earned rewards");
        assertEq(reward.balanceOf(address(user)), expected, "reward tokens reached the victim");
        assertEq(reward.balanceOf(address(vault)), INCENTIVE - expected, "vault paid out exactly that");
    }

    /// Honest flow: deposit, opt in, claim after an hour pays the accrued rewards, and the
    /// next claim an hour later pays the next hour's rewards.
    function test_patched_claimPaysEarnedRewards() public {
        (ERC4626i vault, MockERC20 reward, UserHelper user, uint256 cid) = _setUp();

        vm.warp(1 hours);
        uint256 hour = (DEPOSIT * 1 hours * 100) / 1e18;
        assertEq(user.claim(vault, cid), hour, "first claim pays one hour");
        assertEq(vault.accumulatedOf(cid, address(user)), 0, "accumulated reset after claim");

        vm.warp(2 hours);
        assertEq(user.claim(vault, cid), hour, "second claim pays the next hour");
        assertEq(reward.balanceOf(address(user)), 2 * hour, "user holds two hours of rewards");
        assertEq(reward.balanceOf(address(vault)), INCENTIVE - 2 * hour, "vault paid exactly that");
    }

    /// A third party can still trigger the claim flow for a user (claim pays the user, not
    /// the caller), but a second update in the same block adds 0 and erases nothing.
    function test_patched_sameBlockUpdatesKeepRewards() public {
        (ERC4626i vault, MockERC20 reward, UserHelper user, uint256 cid) = _setUp();

        vm.warp(1 hours);
        uint256 hour = (DEPOSIT * 1 hours * 100) / 1e18;
        address stranger = address(0xBEEF);
        vm.prank(stranger);
        assertEq(vault.claim(cid, address(user)), hour, "stranger-triggered claim pays the user");
        assertEq(user.claim(vault, cid), 0, "same-block second claim: nothing new accrued");
        assertEq(reward.balanceOf(address(user)), hour, "user keeps the full hour");
        assertEq(reward.balanceOf(stranger), 0, "stranger gets nothing");
    }

    function _setUp() internal returns (ERC4626i vault, MockERC20 reward, UserHelper user, uint256 cid) {
        MockERC20 asset = new MockERC20("Mock", "MOCK");
        reward = new MockERC20("Reward", "RWD");
        vault = new ERC4626i(asset);
        user = new UserHelper();

        reward.mint(address(this), INCENTIVE);
        reward.approve(address(vault), INCENTIVE);
        cid = vault.createRewardsCampaign(address(reward), 0, DURATION, INCENTIVE);

        asset.mint(address(this), DEPOSIT);
        asset.approve(address(vault), DEPOSIT);
        vault.deposit(DEPOSIT, address(user));
        user.optIn(vault, cid);
    }
}
