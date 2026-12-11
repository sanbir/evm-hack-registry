// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultETH_V2.RM_UpdateReward
// now requires msg.sender == riskManager, the access check Zokyo recommended for
// TRZN finding 37230. Everything else (storage layout, claim, the Exploit) is unchanged.
import "../patch/src/test/37230-function-rm-updatereward-in-vaulteth-v2-has-no-access-contro.sol";

// Patch verification for finding 37230 (RM_UpdateReward has no access control).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/37230-function-rm-updatereward-in-vaulteth-v2-has-no-access-contro_exp.sol.
//
// Run offline: forge test --offline -vv
contract RMUpdateRewardPatchTest is Test {
    address constant RISK_MANAGER = address(0xBEEF);

    /// Same attack, patched vault: RM_UpdateReward from the Exploit (not the risk
    /// manager) reverts with "risk", so reward is never set and the vault keeps its
    /// 1000 reward tokens.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        VaultETH_V2 vault = exploit.vault();
        RewardToken token = exploit.rewardToken();
        assertEq(vault.riskManager(), RISK_MANAGER, "setup: risk manager is 0xbeef");
        assertEq(token.balanceOf(address(vault)), 1000 ether, "setup: vault funded");

        vm.expectRevert(bytes("risk"));
        exploit.run();

        assertEq(vault.reward(), 0, "reward not set");
        assertEq(vault.claimed(), 0, "nothing claimed");
        assertEq(token.balanceOf(address(vault)), 1000 ether, "vault keeps its 1000 tokens");
        assertEq(token.balanceOf(address(exploit)), 0, "attacker gets nothing");
        assertEq(exploit.taken(), 0, "attacker recorded nothing");
    }

    /// A direct call from any other account is rejected too.
    function test_patched_nonRiskManagerCannotSetReward() public {
        Exploit exploit = new Exploit();
        VaultETH_V2 vault = exploit.vault();

        vm.prank(address(0xB0B));
        vm.expectRevert(bytes("risk"));
        vault.RM_UpdateReward(1000 ether);
        assertEq(vault.reward(), 0, "reward unchanged");
    }

    /// The risk manager can still set the reward, and claim pays exactly that amount.
    function test_patched_riskManagerUpdatesRewardAndClaimPays() public {
        Exploit exploit = new Exploit();
        VaultETH_V2 vault = exploit.vault();
        RewardToken token = exploit.rewardToken();
        address staker = address(0x5747);

        vm.prank(RISK_MANAGER);
        vault.RM_UpdateReward(100 ether);
        assertEq(vault.reward(), 100 ether, "risk manager set the reward");

        vm.prank(staker);
        vault.claim();
        assertEq(token.balanceOf(staker), 100 ether, "claim pays the set reward");
        assertEq(vault.claimed(), 100 ether, "claimed recorded");
        assertEq(vault.reward(), 0, "reward reset after claim");
        assertEq(token.balanceOf(address(vault)), 900 ether, "rest stays in the vault");
    }
}
