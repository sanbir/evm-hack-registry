# Superform: A strategist sandboxed by a strategy-specific hooks root (that excludes the transferErc20 

> **Vulnerability classes:** vuln/theft
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63076-strategisthooksroot-permissions-may-be-circumvented-by-any-s.md -->

## Root cause

A strategist sandboxed by a strategy-specific hooks root (that excludes the transferErc20 hook) escapes the sandbox by supplying a valid GLOBAL Merkle proof + empty strategy proof; validateHook returns true before enforcing the strategy root, so the globally-permitted transferErc20 hook executes and drains 1000 STOLEN-USDC from the vault to the attacker.

```solidity
        // First try to verify against the global root if provided
        if (lengthGlobalProof > 0 && !globalHooksVetoed) {
            // Only validate against global root if it exists
            if (_globalHooksRoot != bytes32(0) && MerkleProof.verify(globalProof, _globalHooksRoot, leaf)) { // @> global proof short-circuits to `true` BEFORE any strategy-root enforcement — a sandboxed strategist escapes
                return true;
            }
```

## Why it's exploitable here

A strategist sandboxed by a strategy-specific hooks root (that excludes the transferErc20 hook) escapes the sandbox by supplying a valid GLOBAL Merkle proof + empty strategy proof; validateHook returns true before enforcing the strategy root, so the globally-permitted transferErc20 hook executes and drains 1000 STOLEN-USDC from the vault to the attacker.

## Attack path

```mermaid
flowchart TD
  S0["Hash up the Merkle proof"]
  S1["Return reconstructed Merkle root"]
  S2["Vault token balance ledger"]
  S3["Read strategy-specific hooks root"]
  S4["Build leaf for requested hook"]
  H["A strategist sandboxed by a strategy-specific hooks root (that exclude"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L38** — Hash up the Merkle proof: Setup: loops over `proof`, hashing pairwise to rebuild a Merkle root up from the leaf.
2. **L41** — Return reconstructed Merkle root: Setup: returns the computed root so `MerkleProof.verify` can compare it against a stored root.
3. **L63** — Vault token balance ledger: Setup: `balanceOf` tracks the USDC the sandboxed strategist will try to drain from the vault.
4. **L136** — Read strategy-specific hooks root: Reads the per-`strategy` hooks root that is meant to sandbox this strategist to a limited hook set.
5. **L161** — Build leaf for requested hook: Builds the Merkle `leaf` for the hook the strategist wants to run, e.g. the fund-moving `transferErc20`.
6. **L183** — Global proof short-circuits check: Root cause: a valid GLOBAL-root proof returns true here before the strategy-specific root is ever enforced, escaping the sandbox.
7. **L184** — Grant hook via global branch: `return true` from the global branch permits `transferErc20`, letting the sandboxed strategist drain 1000 USDC.

## Fix

**Accept global hook proofs only for strategies without their own hooks root.** The global
branch of `SuperVaultAggregator.validateHook` gains one condition,
`_strategyData[strategy].managerHooksRoot == bytes32(0)`. A strategy that has a hooks root of its
own is then validated against that root only. Nothing else changes: the storage layout, the
interface, the veto checks, the strategy branch and the file's `SuperVaultAggregatorFixed` control
are as before.

```diff
-        // First try to verify against the global root if provided
-        if (lengthGlobalProof > 0 && !globalHooksVetoed) {
+        // Global proofs are accepted only while the strategy has no hooks root of its own
+        if (lengthGlobalProof > 0 && !globalHooksVetoed && _strategyData[strategy].managerHooksRoot == bytes32(0)) { // FIX: a strategy root sandboxes the strategist
             // Only validate against global root if it exists
             if (_globalHooksRoot != bytes32(0) && MerkleProof.verify(globalProof, _globalHooksRoot, leaf)) { // @> global proof short-circuits to `true` BEFORE any strategy-root enforcement — a sandboxed strategist escapes
                 return true;
```

**Why it stops the exploit.** The attack needs `validateHook` to accept a valid GLOBAL proof for
the `transferErc20` leaf although the strategy's own root (hooks A and B only) leaves it out. With
the fix the strategy's root disables the global branch, the empty strategy proof fails, and
`validateHook` returns false. `MiniVault.executeTransferHook` reverts with `HOOK_NOT_PERMITTED`,
the whole `run()` is rolled back and the attacker gets 0 of the vault's 1000 STOLEN-USDC. A
strategy proof that does not cover the leaf fails the same way.

**Provenance.** This is the recommendation of the Spearbit review (finding 5.2.1 in the
[report Superform keeps in its repo](https://github.com/superform-xyz/v2-periphery/blob/dev/audits/2025.06.30-cantinacode.pdf)):
when a strategy hooks root exists, disallow global proofs and enforce strategy-level permissions.
Superform resolved the issue (Linear SUP-14317) differently in
[v2-periphery PR #14](https://github.com/superform-xyz/v2-periphery/pull/14)
([commit 6dbf11d](https://github.com/superform-xyz/v2-periphery/commit/6dbf11deb4866ab2ddf0993efa136320c890c4cf)):
global proofs stay valid, but the main strategist can ban individual global leaves with
`changeGlobalLeavesStatus`, and `_validateSingleHook` rejects a banned global leaf. That deny-list
only takes effect after the main strategist bans the leaf, a step this PoC's scenario (a strategy
root that leaves `transferErc20` out) does not contain, so it would not block the unchanged attack;
the patch therefore follows the audit recommendation.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63076-strategisthooksroot-permissions-may-be-circumvented-by-any-s.sol](patch/src/test/63076-strategisthooksroot-permissions-may-be-circumvented-by-any-s.sol);
[test/63076-strategisthooksroot-permissions-may-be-circumvented-by-any-s_patch.sol](test/63076-strategisthooksroot-permissions-may-be-circumvented-by-any-s_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_restrictedStrategist_drainsVaultViaGlobalProof` (control, original code) | PASS: attacker +1000 STOLEN-USDC, vault drained to 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `HOOK_NOT_PERMITTED`, attacker gets 0; on a funded vault `validateHook` returns false and the vault keeps its 1000 STOLEN-USDC |
| `test_patched_globalAndStrategyHooksStillWork` (functionality) | PASS: without a strategy root the global `transferErc20` hook pays out 1000; a sandboxed strategy validates its own hook A and runs a transfer its own root lists |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed aggregator. "Go to the fix" stops on the global branch's condition
that now requires the strategy to have no hooks root of its own.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63076-strategisthooksroot-permissions-may-be-circumvented-by-any-s_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A strategist sandboxed by a strategy-specific hooks root (that excludes the transferErc20 hook) escapes the sandbox by supplying a valid GLO**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
