// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoVault.topOff
// checks agents(agentId) instead of agents(0), the Pashov C-05 recommendation.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/53316-c-05-the-users-are-not-able-to-redeem-their-funds-pashov-aud.sol";

// Patch verification for finding 53316 (OmoVault.topOff only accepts agent id 0).
// The control (the redeem reverts on the original code) is the PoC's own test,
// test/53316-c-05-the-users-are-not-able-to-redeem-their-funds-pashov-aud_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53316PatchTest is Test {
    uint256 internal constant N = 1000 ether;

    /// Same run, patched vault: topOff accepts the registered agent at id 1 and
    /// pays the 1000 AST, so run() hits revert("redeemed") instead of leaving
    /// the balance stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 asset = e.asset();
        OmoVault vault = e.vault();

        vm.expectRevert(bytes("redeemed"));
        e.run();

        // The run was rolled back: the deposit never stuck, the vault is empty,
        // and the Exploit still holds the 2000 AST minted in its constructor.
        assertEq(asset.balanceOf(address(vault)), 0, "vault empty after revert");
        assertEq(asset.balanceOf(address(e)), 2 * N, "constructor mint intact");
        assertFalse(e.redeemReverted(), "redeem did not revert");
        assertEq(e.stuck(), 0, "nothing recorded as stuck");
    }

    /// The patched vault still serves an honest redeem: the registered agent
    /// calls topOff with id 1 and receives the vault balance. A stranger and a
    /// call with the unused id 0 both revert UNAUTHORIZED_AGENT.
    function test_patched_registeredAgentCanRedeem() public {
        MockERC20 asset = new MockERC20();
        OmoAgent account = new OmoAgent();
        OmoVault vault = new OmoVault(asset, false);
        address agent = address(0xA11CE);
        address stranger = address(0xB0B);

        account.setAgent(1, agent);
        asset.mint(address(this), N);
        asset.transfer(address(vault), N);

        vm.prank(stranger);
        vm.expectRevert(bytes("UNAUTHORIZED_AGENT"));
        vault.topOff(address(account), 1);

        vm.prank(agent);
        vm.expectRevert(bytes("UNAUTHORIZED_AGENT"));
        vault.topOff(address(account), 0);

        vm.prank(agent);
        vault.topOff(address(account), 1);

        assertEq(asset.balanceOf(agent), N, "agent paid 1000");
        assertEq(asset.balanceOf(address(vault)), 0, "vault emptied");
        assertEq(asset.balanceOf(stranger), 0, "stranger got nothing");
    }
}
