// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakeManager._registerVault()
// refuses to register more than `maxVaultsPerUser` (10) vaults per account, the per-user
// vault limit StatusL2 shipped in commit 6697432. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65322-any-staker-can-fully-avoid-slashing-by-triggering-oog-revert.sol";

// Patch verification for finding 65322 (slash() evaded by an unbounded vault list).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65322-any-staker-can-fully-avoid-slashing-by-triggering-oog-revert_exp.sol.
//
// Run offline: forge test --offline -vv
contract SlashOOGPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant ALICE = 0x2222222222222222222222222222222222222222;
    address internal constant BOB = 0x3333333333333333333333333333333333333333;

    uint256 internal constant SLASHABLE = 1000 ether;
    uint256 internal constant GAS_CAP = 30_000_000; // the same block gas limit the exploit uses

    /// Same attack, patched StakeManager: the vault flood stops at the 11th registration,
    /// so the whole run reverts and nothing is recorded as un-seized stake.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(StakeManager.StakeManager__MaxVaultsPerUserReached.selector);
        e.run();

        // The run was rolled back: no StakeManager, no marker, no evaded stake recorded.
        assertEq(e.smAddr(), address(0), "run rolled back");
        assertEq(e.markerAddr(), address(0), "no harm marker minted");
        assertEq(e.vaultCount(), 0, "no vault flood recorded");
        assertEq(e.slashableRemaining(), 0, "no un-seized stake recorded");
    }

    /// The attacker's strategy step by step against the patched StakeManager: the vault
    /// list stops at 10, and the same gas-capped slash() then seizes the full stake.
    function test_patched_floodCappedAndSlashSeizesStake() public {
        StakeManager sm = new StakeManager();
        sm.setSlashableStake(ATTACKER, SLASHABLE);

        for (uint256 i = 0; i < 10; i++) {
            vm.prank(ATTACKER);
            sm.createVault();
        }
        vm.prank(ATTACKER);
        vm.expectRevert(StakeManager.StakeManager__MaxVaultsPerUserReached.selector);
        sm.createVault();
        assertEq(sm.vaultCountOf(ATTACKER), 10, "vault list capped at maxVaultsPerUser");

        uint256 g0 = gasleft();
        (bool ok,) = address(sm).call{ gas: GAS_CAP }(abi.encodeWithSelector(StakeManager.slash.selector, ATTACKER));
        uint256 used = g0 - gasleft();
        emit log_named_uint("slash() gas used with 10 vaults", used);

        assertTrue(ok, "slash fits in a block");
        assertLt(used, GAS_CAP, "slash well under the block gas limit");
        assertEq(sm.slashableStake(ATTACKER), 0, "stake seized");
        assertTrue(sm.slashed(ATTACKER), "account slashed");
        assertEq(sm.totalSeized(), SLASHABLE, "1000e18 seized");
    }

    /// Honest users are unaffected: each account can still create vaults up to the cap,
    /// one account reaching the cap does not limit another, rewards aggregate over the
    /// account's vaults, and slashing works.
    function test_patched_vaultRegistrationAndSlashStillWork() public {
        StakeManager sm = new StakeManager();
        assertEq(sm.maxVaultsPerUser(), 10, "cap");

        address[] memory created = new address[](3);
        for (uint256 i = 0; i < 3; i++) {
            vm.prank(ALICE);
            created[i] = sm.createVault();
            assertEq(sm.vaultOwners(created[i]), ALICE, "vault registered to its creator");
            assertEq(sm.vaults(ALICE, i), created[i], "vault appended to the account's list");
        }
        assertTrue(created[0] != created[1] && created[1] != created[2], "distinct vaults");
        assertEq(sm.vaultCountOf(ALICE), 3, "alice has 3 vaults");
        assertEq(sm.rewardsBalanceOfAccount(ALICE), 0, "aggregation over alice's vaults works");

        // Bob fills his quota; Alice can still register more.
        for (uint256 i = 0; i < 10; i++) {
            vm.prank(BOB);
            sm.createVault();
        }
        assertEq(sm.vaultCountOf(BOB), 10, "bob at the cap");
        vm.prank(ALICE);
        sm.createVault();
        assertEq(sm.vaultCountOf(ALICE), 4, "alice unaffected by bob's cap");

        sm.setSlashableStake(ALICE, 5 ether);
        sm.slash(ALICE);
        assertEq(sm.slashableStake(ALICE), 0, "alice slashed");
        assertEq(sm.totalSeized(), 5 ether, "seized amount");
    }
}
