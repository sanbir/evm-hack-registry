// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardVault.exit withdraws
// balance - delegateTotalStaked, the amount Pashov C-01 told Aegis to withdraw, and the
// amount the PoC's RewardVaultFixed already withdraws. Everything else is the vulnerable
// file, including Exploit.run and its require that the exit fail.
import {Exploit, Token, RewardVault, AegisVault} from
    "../patch/src/test/41319-c-01-dos-attack-on-aegis-vault-when-staking-is-enabled-pasho.sol";

// Patch verification for finding 41319 (delegated wei freezes RewardVault.exit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/41319-c-01-dos-attack-on-aegis-vault-when-staking-is-enabled-pasho_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41319PatchTest is Test {
    /// Same attack, patched exit: the vault's 1000 ICHI comes back, so the exploit's own
    /// `require(!ok, "exit succeeded")` reverts and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.token().balanceOf(address(e.aegis())), 1000 ether, "setup: vault holds 1000 ICHI");
        assertEq(e.token().balanceOf(address(e.rewards())), 0, "setup: reward vault empty");
        assertEq(e.token().balanceOf(address(e)), 1, "setup: attacker holds 1 wei");

        vm.expectRevert(bytes("exit succeeded"));
        e.run();

        assertEq(e.token().balanceOf(address(e.aegis())), 1000 ether, "vault still holds its 1000 ICHI");
        assertEq(e.token().balanceOf(address(e.rewards())), 0, "nothing escrowed");
        assertEq(e.rewards().balanceOf(address(e.aegis())), 0, "nothing staked");
        assertEq(e.rewards().delegateTotalOf(address(e.aegis())), 0, "delegation rolled back");
        assertEq(e.token().balanceOf(address(e)), 1, "delegated wei unspent");
        assertFalse(e.exitFailed(), "flag rolled back");
    }

    /// The attack's stake and one delegated wei, without the exploit's assertions: exit
    /// returns the 1000 ICHI self-stake and leaves the wei escrowed.
    function test_patched_exitReturnsOnlySelfStake() public {
        Token token = new Token();
        RewardVault rewards = new RewardVault(token);
        AegisVault aegis = new AegisVault(token, rewards);
        token.mint(address(aegis), 1000 ether);
        token.mint(address(this), 1);

        aegis.stakeSelf(1000 ether);
        token.approve(address(rewards), 1);
        rewards.delegateStake(address(aegis), 1);

        bool ok = aegis.tryExit();
        assertTrue(ok, "exit succeeds");
        assertFalse(aegis.exitFailed(), "not failed");
        assertEq(token.balanceOf(address(aegis)), 1000 ether, "vault recovered self stake");
        assertEq(rewards.balanceOf(address(aegis)), 1, "only the delegated wei remains");
        assertEq(rewards.delegateTotalOf(address(aegis)), 1, "delegation unchanged");
        assertEq(token.balanceOf(address(rewards)), 1, "delegated wei still escrowed");
    }

    /// Honest exit with nothing delegated returns the full stake.
    function test_patched_fullExitWhenNothingDelegated() public {
        Token token = new Token();
        RewardVault rewards = new RewardVault(token);
        AegisVault aegis = new AegisVault(token, rewards);
        token.mint(address(aegis), 1000 ether);

        aegis.stakeSelf(1000 ether);
        assertEq(rewards.balanceOf(address(aegis)), 1000 ether, "staked");

        bool ok = aegis.tryExit();
        assertTrue(ok, "exit succeeds");
        assertFalse(aegis.exitFailed(), "not failed");
        assertEq(token.balanceOf(address(aegis)), 1000 ether, "full stake returned");
        assertEq(rewards.balanceOf(address(aegis)), 0, "nothing left staked");
        assertEq(token.balanceOf(address(rewards)), 0, "reward vault empty");
    }
}
