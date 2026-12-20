// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoVault.topOff pulls,
// pays, and subtracts record.assets instead of the agent's live token balance, as
// Pashov C-03 recommends. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/53314-c-03-users-cant-redeem-funds-due-to-malicious-manipulation-o.sol";

// Patch verification for finding 53314 (topOff treats agentBalance as the redeem amount).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53314-c-03-users-cant-redeem-funds-due-to-malicious-manipulation-o_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53314PatchTest is Test {
    /// Same attack, patched vault: topOff pays the recorded 20, so the exploit's
    /// check that Bob was paid 40 reverts and Alice's 20 stays redeemable.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 asset = e.asset();
        OmoVault vault = e.vault();
        SettlementAgent agent = e.agent();

        vm.expectRevert(bytes("bob was not paid 40"));
        e.run();

        // The run was rolled back: Bob still holds his 20, the agent still holds 20,
        // the vault still holds Alice's 20, and _totalAssets is still 40.
        assertEq(asset.balanceOf(address(e)), 20 ether, "bob donation rolled back");
        assertEq(asset.balanceOf(address(agent)), 20 ether, "agent still holds redeem assets");
        assertEq(asset.balanceOf(address(vault)), 20 ether, "alice assets still in vault");
        assertEq(vault.totalAssets(), 40 ether, "totalAssets not wiped");

        vault.redeem(address(e.alice()), 20 ether);
        assertEq(asset.balanceOf(address(e.alice())), 20 ether, "alice can still redeem");
        assertEq(vault.totalAssets(), 20 ether, "alice redeem accounted");
    }

    /// An honest topOff still pays the recorded redeem, a donation to the agent
    /// does not inflate that payout, and the remaining assets can be redeemed.
    function test_patched_topOffPaysRecordAndRedeemStillWorks() public {
        MockERC20 asset = new MockERC20();
        OmoAgent account = new OmoAgent();
        SettlementAgent agent = new SettlementAgent();
        OmoVault vault = new OmoVault(asset, account, false);
        Sink bob = new Sink();
        Sink alice = new Sink();

        account.setAgent(0, address(agent));
        vault.setRecord(address(bob), 20 ether);
        asset.mint(address(vault), 20 ether);
        asset.mint(address(agent), 20 ether);
        asset.mint(address(this), 20 ether);
        asset.transfer(address(agent), 20 ether);

        agent.arm(asset, address(vault));
        agent.settle(vault);

        assertEq(asset.balanceOf(address(bob)), 20 ether, "bob paid record.assets");
        assertEq(asset.balanceOf(address(agent)), 20 ether, "donation stays with agent");
        assertEq(vault.totalAssets(), 20 ether, "totalAssets after topOff");
        assertEq(asset.balanceOf(address(vault)), 20 ether, "alice assets still in vault");

        vault.redeem(address(alice), 20 ether);
        assertEq(asset.balanceOf(address(alice)), 20 ether, "alice redeemed");
        assertEq(vault.totalAssets(), 0, "vault accounting empty");
        assertEq(asset.balanceOf(address(vault)), 0, "vault cash empty");
    }
}
