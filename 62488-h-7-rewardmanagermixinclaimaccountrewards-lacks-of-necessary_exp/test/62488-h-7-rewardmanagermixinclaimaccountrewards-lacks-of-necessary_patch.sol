// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): when the caller is not a
// lending router, RewardVault.claimAccountRewards now requires msg.sender == account,
// the check Notional shipped in notional-finance/notional-exponent PR #16. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62488-h-7-rewardmanagermixinclaimaccountrewards-lacks-of-necessary.sol";

// Patch verification for finding 62488 (claimAccountRewards accepts any account).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62488-h-7-rewardmanagermixinclaimaccountrewards-lacks-of-necessary_exp.sol.
//
// Run offline: forge test --offline -vv
contract RewardMorphoPatchTest is Test {
    address constant MORPHO_ADDR = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb;

    /// Same attack, patched vault: a third party can no longer claim for MORPHO,
    /// so the rewards stay in the vault for the users they belong to.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        RewardVault vault = exploit.vault();
        MockERC20 rewardToken = exploit.rewardToken();
        assertEq(vault.balanceOf(MORPHO_ADDR), 1000e18, "setup: shares sit on MORPHO");
        assertEq(vault.rewardPool(), 100e18, "setup: 100 RWD to distribute");

        // require(msg.sender == account) has no reason string: empty revert data.
        vm.expectRevert(bytes(""));
        exploit.run();

        assertEq(rewardToken.balanceOf(MORPHO_ADDR), 0, "MORPHO received nothing");
        assertEq(rewardToken.balanceOf(address(vault)), 100e18, "vault keeps all rewards");
        assertEq(vault.rewardPool(), 100e18, "reward pool untouched");
        assertEq(vault.claimed(MORPHO_ADDR), 0, "nothing booked to MORPHO");
    }

    /// The router path is unchanged: a lending router claims for its user with the
    /// user's collateral shares, and the user is paid.
    function test_patched_lendingRouterClaimsForUser() public {
        (RewardVault vault, MockERC20 rewardToken, AddressRegistry registry) = _deployFunded();
        address router = makeAddr("lendingRouter");
        address user = makeAddr("user");
        registry.setLendingRouter(router, true);

        vm.prank(router);
        uint256 paid = vault.claimAccountRewards(user, 1000e18);

        assertEq(paid, 100e18, "full share of rewards");
        assertEq(rewardToken.balanceOf(user), 100e18, "user paid");
        assertEq(vault.rewardPool(), 0, "pool drained to the right user");
    }

    /// A native share holder can still claim its own rewards, and nobody else can
    /// claim them on its behalf.
    function test_patched_accountClaimsForItself() public {
        (RewardVault vault, MockERC20 rewardToken,) = _deployFunded();

        vm.prank(makeAddr("stranger"));
        vm.expectRevert(bytes(""));
        vault.claimAccountRewards(MORPHO_ADDR, type(uint256).max);

        vm.prank(MORPHO_ADDR);
        uint256 paid = vault.claimAccountRewards(MORPHO_ADDR, 0);
        assertEq(paid, 100e18, "holder claims its own share");
        assertEq(rewardToken.balanceOf(MORPHO_ADDR), 100e18, "holder paid");
    }

    function _deployFunded() internal returns (RewardVault vault, MockERC20 rewardToken, AddressRegistry registry) {
        rewardToken = new MockERC20("Reward", "RWD");
        registry = new AddressRegistry();
        vault = new RewardVault(rewardToken, registry, MORPHO_ADDR);
        vault.enterPosition(address(this), 1000e18);
        rewardToken.mint(address(this), 100e18);
        rewardToken.approve(address(vault), 100e18);
        vault.fundRewards(100e18);
    }
}
