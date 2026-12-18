// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
// The Playground's attack contract: replays the historical attack-tx initcode (factory,
// helper and ~100 EIP-1167 claim clones) and forwards any BNB to its owner. Reused unchanged.
import "./2026-05-BlastFOMOVault.sol";

// Patch verification for BlastFOMOVault (BSC, May 2026).
//
// The fix (patch/fix.diff): claimBonus() requires `msg.sender == tx.origin`, so a contract
// (here a freshly created claim clone) can no longer claim. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/src/BlastFOMOVault.sol)
// compiled with the on-chain contract's exact compiler settings, immutables carried over;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-05-BlastFOMOVault_exp --match-path test/BlastFOMOVault_patch.sol -vv

interface IBlastFOMOVault {
    function claimBonus(address referrer) external;
    function bonusPool() external view returns (uint256);
    function blastRound() external view returns (uint256);
    function hypeScoreStored() external view returns (uint256);
    function threshold() external view returns (uint256);
    function isBlastMode() external view returns (bool);
    function lastClaimedRound(address user) external view returns (uint256);
    function getClaimableBonus(address user) external view returns (uint256);
}

/// A contract claimer, as the attack's clones are: calls claimBonus itself.
contract ContractClaimer {
    function claim(IBlastFOMOVault vault) external {
        vault.claimBonus(address(0));
    }

    receive() external payable {}
}

contract BlastFOMOVaultPatchTest is Test {
    address constant ATTACKER = 0xAEA29218262dc6b0904Ca077f6527C49dfd426D9;
    address constant VAULT_ADDR = 0xbFb18B2C1c1B6B099F0E2b1E962c03210f24900E;
    address constant TAX_PROCESSOR = 0x857115364e65db01Fc8a92A0541B4dcE415d587a;
    uint256 constant FORK_BLOCK = 97_306_496;
    string constant PATCHED_RUNTIME = "patch/runtime/0xbfb18b2c1c1b6b099f0e2b1e962c03210f24900e.hex";

    IBlastFOMOVault constant vault = IBlastFOMOVault(VAULT_ADDR);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", FORK_BLOCK);
        vm.label(ATTACKER, "Attacker");
        vm.label(VAULT_ADDR, "BlastFOMOVault");
        vm.label(TAX_PROCESSOR, "TaxProcessor");
    }

    function _applyPatch() internal {
        vm.etch(VAULT_ADDR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployExploit() internal returns (BlastFOMOVaultExploit exploit) {
        exploit = new BlastFOMOVaultExploit(ATTACKER);
    }

    /// Control: on the original vault the clone-churn attack drains the bonus pool.
    function test_vulnerable_cloneClaimsDrainVault() public {
        BlastFOMOVaultExploit exploit = _deployExploit();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 vaultBefore = VAULT_ADDR.balance;

        vm.prank(ATTACKER, ATTACKER);
        exploit.attack();

        uint256 profit = ATTACKER.balance - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker BNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: vault BNB before", vaultBefore, 18);
        emit log_named_decimal_uint("vulnerable: vault BNB after", VAULT_ADDR.balance, 18);
        emit log_named_decimal_uint("vulnerable: bonusPool after", vault.bonusPool(), 18);
        assertGt(profit, 1.2 ether, "vulnerable vault should be drained");
        assertLt(VAULT_ADDR.balance, vaultBefore, "vault BNB reduced");
    }

    /// The patched vault: the same attack reverts (no clone can claim, so the flash loan
    /// cannot be repaid) and no BNB leaves the vault.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        BlastFOMOVaultExploit exploit = _deployExploit();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 vaultBefore = VAULT_ADDR.balance;
        uint256 poolBefore = vault.bonusPool();
        uint256 roundBefore = vault.blastRound();

        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(bytes("CREATE failed"));
        exploit.attack();

        emit log_named_decimal_uint("patched: vault BNB kept", VAULT_ADDR.balance, 18);
        emit log_named_decimal_uint("patched: bonusPool kept", vault.bonusPool(), 18);
        emit log_named_decimal_uint("patched: attacker BNB", ATTACKER.balance, 18);
        assertEq(VAULT_ADDR.balance, vaultBefore, "vault BNB unchanged");
        assertEq(vault.bonusPool(), poolBefore, "bonusPool unchanged");
        assertEq(vault.blastRound(), roundBefore, "no round opened or claimed");
        assertEq(ATTACKER.balance, attackerBefore, "attacker gains nothing");
    }

    /// The patched vault still runs Blast Mode: TaxProcessor revenue opens a round, an EOA
    /// claims its share (with a referrer) exactly once, and a contract claimer is refused.
    function test_patched_eoaClaimsOncePerRound() public {
        _applyPatch();
        // Open a blast round the normal way: tax revenue from the TaxProcessor lifts hype over the threshold.
        uint256 roundBefore = vault.blastRound();
        vm.deal(TAX_PROCESSOR, 10 ether);
        vm.prank(TAX_PROCESSOR);
        (bool ok,) = VAULT_ADDR.call{value: 5 ether}("");
        assertTrue(ok, "tax revenue accepted");
        assertEq(vault.blastRound(), roundBefore + 1, "blast round opened");
        assertTrue(vault.isBlastMode(), "blast mode on");

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        uint256 pool = vault.bonusPool();
        uint256 expected = vault.getClaimableBonus(alice);
        assertGt(expected, 0, "alice has a claimable bonus");
        uint256 referral = (expected * 200) / 10_000;

        vm.prank(alice, alice);
        vault.claimBonus(bob);
        assertEq(alice.balance, expected - referral, "alice receives her bonus");
        assertEq(bob.balance, referral, "referrer receives 2% of it");
        assertEq(vault.bonusPool(), pool - expected, "paid from bonusPool");
        assertEq(vault.lastClaimedRound(alice), vault.blastRound(), "claim recorded");
        emit log_named_decimal_uint("patched: alice bonus", alice.balance, 18);
        emit log_named_decimal_uint("patched: bob referral", bob.balance, 18);

        // Once per round.
        vm.prank(alice, alice);
        vm.expectRevert(bytes(unicode"Already claimed / 当前轮次已领取"));
        vault.claimBonus(address(0));

        // A contract claimer (like the attack's clones) is refused, even when an EOA starts the tx.
        ContractClaimer claimer = new ContractClaimer();
        uint256 poolBeforeContract = vault.bonusPool();
        vm.prank(bob, bob);
        vm.expectRevert(bytes(unicode"EOA only / 仅限外部账户领取"));
        claimer.claim(vault);
        assertEq(vault.bonusPool(), poolBeforeContract, "contract claim pays nothing");
    }
}
