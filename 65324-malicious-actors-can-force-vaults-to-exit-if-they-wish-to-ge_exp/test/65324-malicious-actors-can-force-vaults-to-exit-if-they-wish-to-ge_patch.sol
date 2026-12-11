// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakeManager.registerVault()
// becomes registerVault(address vault), callable only by the vault factory, with the
// trusted-codehash check applied to the vault being registered. This is the fix StatusL2
// shipped in status-network-monorepo commit 5e93ecb. The vault double still sends the
// old registerVault() calldata (through IStakeManagerV1, since the patched manager no
// longer declares it).
import "../patch/src/test/65324-malicious-actors-can-force-vaults-to-exit-if-they-wish-to-ge.sol";

/// Minimal double of the real VaultFactory after the fix: it creates the vault with the
/// CALLER as owner and then registers it with the manager.
contract VaultFactoryDouble {
    StakeManager public immutable stakeManager;

    constructor(StakeManager _stakeManager) {
        stakeManager = _stakeManager;
    }

    function createVault() external returns (StakeVaultDouble vault) {
        vault = new StakeVaultDouble(msg.sender);
        stakeManager.registerVault(address(vault));
    }
}

/// A contract whose codehash is not whitelisted (used to show the codehash check still applies).
contract NotAVault {
    address public owner = address(0xBEEF);
}

// Patch verification for finding 65324 (malicious actors can force vaults to exit if
// they wish to get rewards). The control (the attack succeeds on the original code) is
// the PoC's own test, test/65324-malicious-actors-can-force-vaults-to-exit-if-they-wish-to-ge_exp.sol.
//
// Run offline: forge test --offline -vv
contract ForceVaultExitPatchTest is Test {
    uint256 internal constant SPAM_COUNT = 1200;
    uint256 internal constant BLOCK_GAS_LIMIT = 30_000_000;
    uint256 internal constant REWARD_AMOUNT = 5_000 ether;

    address internal victim = address(uint160(uint256(keccak256("STATUSL2_VICTIM"))));
    address internal attacker = address(0x1111111111111111111111111111111111111111);

    MiniToken internal reward;
    StakeManager internal sm;
    VaultFactoryDouble internal factory;

    /// Same Exploit, same calls, patched StakeManager: the first vault self-registration
    /// hits no function and reverts, so run() reverts before any vault is attached to the
    /// victim and nothing is locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(e.victimVaultCount(), 0, "no vaults attached to the victim");
        assertFalse(e.redeemReverted(), "redeem was never blocked");
        assertEq(e.lockedRewards(), 0, "no rewards locked");
        assertEq(e.markerAddr(), address(0), "harm marker never minted");
        assertEq(e.sinkMarkerBalance(), 0, "SINK holds no LOCKED-REWARD");
    }

    function _deployProtocol() internal {
        reward = new MiniToken("Karma", "KARMA");
        sm = new StakeManager(address(reward), address(this));
        factory = new VaultFactoryDouble(sm);
        sm.setVaultFactory(address(factory));

        StakeVaultDouble probe = new StakeVaultDouble(victim);
        sm.setTrustedCodehash(address(probe).codehash, true);
    }

    /// The attack in the deployed setting: the victim has a factory-created vault with
    /// 5,000 KARMA accrued. The attacker deploys 1,200 vaults with the trusted codehash
    /// naming the victim as owner and tries both entry points. Every attempt reverts,
    /// vaults[victim] keeps its single vault, and the victim redeems all 5,000 KARMA
    /// within a 30M-gas block.
    function test_patched_attackerCannotInflateVictimVaults() public {
        _deployProtocol();

        vm.prank(victim);
        StakeVaultDouble honest = factory.createVault();
        sm.__seedAccruedRewards(address(honest), REWARD_AMOUNT, 1e27);
        reward.mint(address(sm), REWARD_AMOUNT);

        vm.startPrank(attacker);
        uint256 failed;
        for (uint256 i = 0; i < SPAM_COUNT; i++) {
            StakeVaultDouble mal = new StakeVaultDouble(victim);
            assertEq(address(mal).codehash, address(honest).codehash, "attacker vault has the trusted codehash");
            // Old path: the vault registers itself (same calldata as the vulnerable run).
            try mal.register(address(sm)) {} catch { failed++; }
        }
        // New path, called directly by the attacker: factory-only.
        StakeVaultDouble direct = new StakeVaultDouble(victim);
        vm.expectRevert(StakeManager.StakeManager__Unauthorized.selector);
        sm.registerVault(address(direct));
        vm.stopPrank();

        assertEq(failed, SPAM_COUNT, "every self-registration failed");
        assertEq(sm.getVaults(victim).length, 1, "victim still has only the factory vault");

        (bool ok, bytes memory ret) =
            address(sm).call{ gas: BLOCK_GAS_LIMIT }(abi.encodeWithSelector(StakeManager.redeemRewards.selector, victim));
        assertTrue(ok, "redeem fits in a 30M-gas block");
        assertEq(abi.decode(ret, (uint256)), REWARD_AMOUNT, "victim redeemed all accrued rewards");
        assertEq(reward.balanceOf(victim), REWARD_AMOUNT, "victim received 5,000 KARMA");
        assertEq(reward.balanceOf(address(sm)), 0, "nothing stranded in the manager");
    }

    /// Honest flow through the patched manager: the factory creates and registers vaults
    /// for their creators, the codehash check still applies, re-registration is rejected,
    /// and only the admin can set the factory.
    function test_patched_factoryRegistrationAndRedeemWork() public {
        _deployProtocol();

        vm.prank(victim);
        StakeVaultDouble v1 = factory.createVault();
        vm.prank(victim);
        StakeVaultDouble v2 = factory.createVault();
        address alice = address(0xA11CE);
        // The double stores its owner as an immutable, so its codehash depends on the owner
        // (the real vaults are clones and share one codehash): whitelist alice's variant too.
        sm.setTrustedCodehash(address(new StakeVaultDouble(alice)).codehash, true);
        vm.prank(alice);
        StakeVaultDouble va = factory.createVault();

        assertEq(sm.getVaults(victim).length, 2, "victim has two vaults");
        assertEq(sm.vaultOwners(address(v1)), victim, "v1 owned by its creator");
        assertEq(sm.vaultOwners(address(v2)), victim, "v2 owned by its creator");
        assertEq(sm.getVaults(alice).length, 1, "alice has one vault");
        assertEq(sm.vaultOwners(address(va)), alice, "alice's vault owned by alice");

        // The factory cannot register a vault twice or a contract with an untrusted codehash.
        vm.startPrank(address(factory));
        vm.expectRevert(StakeManager.StakeManager__VaultAlreadyRegistered.selector);
        sm.registerVault(address(v1));
        NotAVault other = new NotAVault();
        vm.expectRevert(TrustedCodehashAccess.TrustedCodehashAccess__UnauthorizedCodehash.selector);
        sm.registerVault(address(other));
        vm.stopPrank();

        // Only the admin can point the manager at a factory.
        vm.prank(attacker);
        vm.expectRevert(bytes("not admin"));
        sm.setVaultFactory(attacker);
        assertEq(sm.vaultFactory(), address(factory), "factory unchanged");

        // Rewards accrued on both of the victim's vaults are redeemed in one call.
        sm.__seedAccruedRewards(address(v1), 3_000 ether, 1e27);
        sm.__seedAccruedRewards(address(v2), 2_000 ether, 1e27);
        reward.mint(address(sm), REWARD_AMOUNT);
        uint256 redeemed = sm.redeemRewards(victim);
        assertEq(redeemed, REWARD_AMOUNT, "redeemed rewards of both vaults");
        assertEq(reward.balanceOf(victim), REWARD_AMOUNT, "victim received 5,000 KARMA");
    }
}
