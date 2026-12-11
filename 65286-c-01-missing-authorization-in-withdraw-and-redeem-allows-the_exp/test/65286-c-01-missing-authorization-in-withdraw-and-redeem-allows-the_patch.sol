// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PearVault.redeem() and
// PearVault.withdraw() now require msg.sender to be the share owner or to spend the
// owner's allowance, as the Shieldify review recommended. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65286-c-01-missing-authorization-in-withdraw-and-redeem-allows-the.sol";

// Patch verification for finding 65286 (Pear Vault C-01, missing authorization in
// withdraw()/redeem()). The control (the attack succeeds on the original code) is the
// PoC's own test, test/65286-c-01-missing-authorization-in-withdraw-and-redeem-allows-the_exp.sol.
//
// Run offline: forge test --offline -vv
contract PearVaultPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant VICTIM = 0x0000000000000000000000000000000000000B0b;
    address internal constant SPENDER = address(uint160(0x5E1));

    uint256 internal constant DEPOSIT = 1000 ether;

    function _victimDeposits() internal returns (MiniToken asset, PearVault vault) {
        asset = new MiniToken("Stolen Asset", "STOLEN-ASSET");
        vault = new PearVault(asset);
        asset.mint(VICTIM, DEPOSIT);
        vm.startPrank(VICTIM);
        asset.approve(address(vault), DEPOSIT);
        vault.deposit(DEPOSIT, VICTIM);
        vm.stopPrank();
        assertEq(vault.balanceOf(VICTIM), DEPOSIT, "setup: victim holds 1000e18 shares");
    }

    /// Same attack, patched vault: the Exploit (no allowance from the victim) calls
    /// redeem(victimShares, ATTACKER, VICTIM). The new check spends the missing
    /// allowance and reverts, so the whole run() is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken asset = MiniToken(e.assetAddr());
        PearVault vault = PearVault(e.vaultAddr());

        vm.expectRevert(bytes("ERC20: insufficient allowance"));
        e.run();

        // Nothing reached the attacker and no shares were burned.
        assertEq(asset.balanceOf(ATTACKER), 0, "attacker received nothing");
        assertEq(e.attackerAssetAfter(), 0, "run() never recorded a theft");
        assertEq(vault.totalSupply(), 0, "deposit and redeem both rolled back");
    }

    /// The same theft against a victim who deposited on their own: both entry points
    /// revert and the victim keeps all shares and all underlying stays in the vault.
    function test_patched_victimSharesSafeOnBothPaths() public {
        (MiniToken asset, PearVault vault) = _victimDeposits();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("ERC20: insufficient allowance"));
        vault.redeem(DEPOSIT, ATTACKER, VICTIM);

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("ERC20: insufficient allowance"));
        vault.withdraw(DEPOSIT, ATTACKER, VICTIM);

        assertEq(vault.balanceOf(VICTIM), DEPOSIT, "victim keeps 1000e18 shares");
        assertEq(asset.balanceOf(address(vault)), DEPOSIT, "vault keeps the 1000e18 underlying");
        assertEq(asset.balanceOf(ATTACKER), 0, "attacker received nothing");
    }

    /// Honest flows still work: the owner redeems and withdraws without any allowance.
    function test_patched_ownerCanRedeemAndWithdraw() public {
        (MiniToken asset, PearVault vault) = _victimDeposits();

        vm.startPrank(VICTIM);
        assertEq(vault.redeem(400 ether, VICTIM, VICTIM), 400 ether, "owner redeems 400 shares");
        assertEq(vault.withdraw(600 ether, VICTIM, VICTIM), 600 ether, "owner withdraws 600 assets");
        vm.stopPrank();

        assertEq(asset.balanceOf(VICTIM), DEPOSIT, "owner got all 1000e18 back");
        assertEq(vault.balanceOf(VICTIM), 0, "all owner shares burned");
    }

    /// ERC4626 delegation still works: an approved spender can redeem/withdraw for
    /// the owner up to the allowance, and the allowance is consumed.
    function test_patched_approvedSpenderUsesAllowance() public {
        (MiniToken asset, PearVault vault) = _victimDeposits();

        vm.prank(VICTIM);
        vault.approve(SPENDER, 500 ether);

        vm.startPrank(SPENDER);
        vault.redeem(300 ether, SPENDER, VICTIM);
        assertEq(vault.allowance(VICTIM, SPENDER), 200 ether, "redeem spent 300 of the allowance");
        vault.withdraw(200 ether, SPENDER, VICTIM);
        assertEq(vault.allowance(VICTIM, SPENDER), 0, "withdraw spent the remaining 200");

        // One share beyond the allowance is refused.
        vm.expectRevert(bytes("ERC20: insufficient allowance"));
        vault.redeem(1, SPENDER, VICTIM);
        vm.stopPrank();

        assertEq(asset.balanceOf(SPENDER), 500 ether, "spender received 500e18");
        assertEq(vault.balanceOf(VICTIM), 500 ether, "owner keeps the other 500e18 shares");
    }
}
