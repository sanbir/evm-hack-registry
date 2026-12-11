// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SuperVaultAggregator.validateHook
// accepts a GLOBAL proof only when the strategy has no hooks root of its own, so a strategy
// root sandboxes its strategist (Spearbit's recommendation for this finding). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    MiniToken,
    MiniVault,
    SuperVaultAggregator,
    ISuperVaultAggregator
} from "../patch/src/test/63076-strategisthooksroot-permissions-may-be-circumvented-by-any-s.sol";

// Patch verification for finding 63076 (strategistHooksRoot bypassed via a global proof).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63076-strategisthooksroot-permissions-may-be-circumvented-by-any-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract StrategistHooksRootPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant AMOUNT = 1000 * 1e6; // 1000 STOLEN-USDC (6 decimals)

    address internal constant TRANSFER_HOOK = address(uint160(0xF1F1));
    address internal constant DEPOSIT_HOOK = address(uint160(0xD3D3));
    address internal constant STRAT_HOOK_A = address(uint160(0xA1A1));
    address internal constant STRAT_HOOK_B = address(uint160(0xB2B2));

    /// Same attack, patched aggregator: the sandboxed strategist's global proof is no longer
    /// accepted, the vault refuses the transfer hook and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = MiniToken(e.tokenAddr());

        vm.expectRevert(bytes("HOOK_NOT_PERMITTED"));
        e.run();

        assertEq(token.balanceOf(ATTACKER), 0, "attacker got nothing");
        assertEq(e.attackerStolen(), 0, "no theft recorded");

        // The same bypass against a funded vault on the patched aggregator, step by step:
        // the vault keeps its 1000 STOLEN-USDC.
        (SuperVaultAggregator agg, MiniVault vault, MiniToken t, bytes memory hookArgs, bytes32[] memory globalProof,)
        = _sandboxedSetup(false);

        ISuperVaultAggregator.ValidateHookArgs memory a = ISuperVaultAggregator.ValidateHookArgs({
            hookAddress: TRANSFER_HOOK, hookArgs: hookArgs, globalProof: globalProof, strategyProof: new bytes32[](0)
        });
        assertFalse(agg.validateHook(address(this), a), "global proof rejected for a sandboxed strategy");

        vm.expectRevert(bytes("HOOK_NOT_PERMITTED"));
        vault.executeTransferHook(TRANSFER_HOOK, hookArgs, globalProof, new bytes32[](0));
        assertEq(t.balanceOf(address(vault)), AMOUNT, "vault keeps its 1000 STOLEN-USDC");
        assertEq(t.balanceOf(ATTACKER), 0, "attacker balance unchanged");
    }

    /// Hooks still work: a strategy WITHOUT its own root uses the global list (the global
    /// transferErc20 hook moves funds), and a sandboxed strategy runs the hooks its own root
    /// permits, including a transfer when its root lists it.
    function test_patched_globalAndStrategyHooksStillWork() public {
        // 1. No strategy root: global permissions apply, as before.
        (SuperVaultAggregator agg, MiniVault vault, MiniToken t, bytes memory hookArgs, bytes32[] memory globalProof,)
        = _sandboxedSetup(false);
        agg.setStrategyHooksRoot(address(this), bytes32(0));
        vault.executeTransferHook(TRANSFER_HOOK, hookArgs, globalProof, new bytes32[](0));
        assertEq(t.balanceOf(ATTACKER), AMOUNT, "global transfer hook works for an unrestricted strategy");
        assertEq(t.balanceOf(address(vault)), 0, "vault paid out");

        // 2. Sandboxed strategy: a hook in its own root validates with the strategy proof.
        (SuperVaultAggregator agg2,,,,, bytes32 leafB) = _sandboxedSetup(false);
        bytes32[] memory proofA = new bytes32[](1);
        proofA[0] = leafB;
        ISuperVaultAggregator.ValidateHookArgs memory a = ISuperVaultAggregator.ValidateHookArgs({
            hookAddress: STRAT_HOOK_A,
            hookArgs: abi.encode(uint256(1)),
            globalProof: new bytes32[](0),
            strategyProof: proofA
        });
        assertTrue(agg2.validateHook(address(this), a), "strategy-permitted hook A validates");

        // 3. Sandboxed strategy whose own root lists the transfer: it runs via the strategy proof.
        (, MiniVault vault3, MiniToken t3, bytes memory hookArgs3, bytes32[] memory globalProof3,) = _sandboxedSetup(true);
        bytes32[] memory strategyProof = new bytes32[](1);
        strategyProof[0] = _createLeaf(STRAT_HOOK_A, abi.encode(uint256(1)));
        vault3.executeTransferHook(TRANSFER_HOOK, hookArgs3, globalProof3, strategyProof);
        assertEq(t3.balanceOf(ATTACKER), AMOUNT, "transfer permitted by the strategy root still works");
    }

    /// Builds the PoC's scenario on a fresh PATCHED aggregator with this contract as the
    /// strategist: the global root lists transferErc20 + a deposit hook; the strategy root lists
    /// hooks A and B (or, with transferInStrategyRoot, hook A and transferErc20). Vault funded
    /// with 1000 STOLEN-USDC.
    function _sandboxedSetup(bool transferInStrategyRoot)
        internal
        returns (
            SuperVaultAggregator agg,
            MiniVault vault,
            MiniToken token,
            bytes memory hookArgs,
            bytes32[] memory globalProof,
            bytes32 leafB
        )
    {
        token = new MiniToken("Stolen USDC", "STOLEN-USDC", 6);
        agg = new SuperVaultAggregator();
        vault = new MiniVault(ISuperVaultAggregator(address(agg)), address(this), token);

        hookArgs = abi.encode(ATTACKER, AMOUNT);
        bytes32 leafTransfer = _createLeaf(TRANSFER_HOOK, hookArgs);
        bytes32 leafDeposit = _createLeaf(DEPOSIT_HOOK, abi.encode(address(0), uint256(0)));
        agg.setGlobalHooksRoot(_hashPair(leafTransfer, leafDeposit));
        globalProof = new bytes32[](1);
        globalProof[0] = leafDeposit;

        bytes32 leafA = _createLeaf(STRAT_HOOK_A, abi.encode(uint256(1)));
        leafB = transferInStrategyRoot ? leafTransfer : _createLeaf(STRAT_HOOK_B, abi.encode(uint256(2)));
        agg.setStrategyHooksRoot(address(this), _hashPair(leafA, leafB));

        token.mint(address(vault), AMOUNT);
    }

    function _createLeaf(address hookAddress, bytes memory hookArgs) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(hookAddress, hookArgs))));
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }
}
