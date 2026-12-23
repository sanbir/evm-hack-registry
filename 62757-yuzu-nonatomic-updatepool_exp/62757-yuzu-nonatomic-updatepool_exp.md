# Yuzu non-atomic updatePool sandwich — AuditVault 62757

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62757.md -->
<!-- date: 2025-08 -->

> **Vulnerability classes:** vuln/defi/sandwich-attack · vuln/oracle/spot-price

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 62757 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/62757-yuzu-nonatomic-updatepool.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

A donation can be inserted before updatePool, changing the spot-derived pool value in the same transaction sequence.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/62757-yuzu-nonatomic-updatepool.sol](test/62757-yuzu-nonatomic-updatepool.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

## Root cause

The vulnerable operation omits the validation or state update required by the report, so the resulting state no longer matches the intended invariant.

## Preconditions

The affected entry point is deployed and reachable; no privileged role is needed in this reduced reproduction.

## Attack walkthrough

1. Deploy the reduced victim from `Exploit`.
2. Execute the reported call sequence.
3. Assert the resulting state mismatch in `test_exploit`.

## Diagrams

```mermaid
flowchart TD
    A[Attacker] --> B[Vulnerable entry point]
    B --> C[Missing check or state update]
    C --> D[Incorrect state / denial of service]
```

## Remediation

Validate caller-controlled inputs and perform the accounting/state transition atomically before any external effect. Add a regression test for the reported invariant.

## Fix

**Allow the pool update only while user operations are paused.** `updatePool()` gets a `whenPaused` modifier and `donate()` a `whenNotPaused` modifier, with an admin-only `pause()`/`unpause()`. The reduction had no pause state, so it is added after the existing variable (`reserve` stays in slot 0, `paused` takes slot 1, `admin` is an immutable set to the deployer). The signatures of `donate()`, `updatePool()` and the `Exploit` are unchanged. This is the `whenPaused` part of the fix Yuzu shipped for this finding ([commit 85076ff, "fix: [H-02]"](https://github.com/Telos-Consilium/ouroboros-contracts/commit/85076ff47855346d23945e446cf4edac9bad41f9)).

```diff
 contract Vulnerable {
-    uint256 public reserve = 100; function donate(uint256 amount) external { reserve += amount; } function updatePool() external view returns (uint256) { return 1000 / reserve; }
+    uint256 public reserve = 100; function donate(uint256 amount) external whenNotPaused { reserve += amount; } function updatePool() external view whenPaused returns (uint256) { return 1000 / reserve; }
+    // Fix: the pool update runs only while user operations are paused, so no deposit or redemption can land between the two.
+    error EnforcedPause(); error ExpectedPause(); error Unauthorized(); address public immutable admin = msg.sender; bool public paused;
+    modifier whenNotPaused() { if (paused) revert EnforcedPause(); _; } modifier whenPaused() { if (!paused) revert ExpectedPause(); _; }
+    function pause() external { if (msg.sender != admin) revert Unauthorized(); paused = true; } function unpause() external { if (msg.sender != admin) revert Unauthorized(); paused = false; }
 }
```

**Why it stops the exploit.** The attack donates 100 and then calls `updatePool()` in the same sequence, so the update reads the shifted reserve (1000 / 200 = 5). On the patched code the donation still goes through, because the pool is open. The update then reverts with `ExpectedPause()`, because it may only run while user operations are paused. `attack()` reverts with it, the donation is rolled back, the reserve stays 100 and `success` stays false. An update now runs only after the admin pauses, and no user operation can change the pool until the admin unpauses.

**Provenance.** The Pashov Audit Group review of YuzuUSD (H-02, marked Resolved) recommended making `updatePool()` callable only while the protocol is paused and/or adding a cooldown after admin updates. Yuzu's fix commit adds `whenPaused` to `YuzuILP.updatePool()`. It also adds a `currentPoolSize` argument that must equal the stored `poolSize`. In `YuzuProto`, deposits and redemptions were already `whenNotPaused`, and `pause()`/`unpause()` were `ADMIN_ROLE`-only. This patch adopts the `whenPaused` guard and gives `donate()`, the model's user operation, the same `whenNotPaused` guard. It leaves out the `currentPoolSize` argument, because the model's `updatePool()` is a no-argument view that the unchanged `Exploit` calls; the pause alone removes the interleaving. In this model the `Exploit` deploys the `Vulnerable`, so it is the admin, but the attack never pauses.

**Verified with Foundry.** Patched contract: [patch/src/test/62757-yuzu-nonatomic-updatepool.sol](patch/src/test/62757-yuzu-nonatomic-updatepool.sol). Test: [test/62757-yuzu-nonatomic-updatepool_patch.sol](test/62757-yuzu-nonatomic-updatepool_patch.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the donation moves the reserve to 200 and `updatePool()` returns 5 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `ExpectedPause()`; reserve stays 100, `success` false, pool not paused |
| `test_patched_updatePoolWhilePausedStillWorks` (functionality) | PASS: a donation while open moves the reserve to 200; after `pause()` the update returns 5, a donation reverts with `EnforcedPause()`; after `unpause()` donations work again (reserve 500) and the update reverts |
| `test_patched_onlyAdminCanPause` (functionality) | PASS: a non-admin `pause()`/`unpause()` reverts with `Unauthorized()`; the admin can pause |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to the `updatePool()` call in `attack()` (line 23), where the call reverts with `ExpectedPause()`. The changed lines are 7-11 of the same file, marked +: `whenPaused` on `updatePool()` (line 7) and its check (line 10). The Playground has no separate source view for the `Vulnerable` instance the `Exploit` deploys, so the fix is pointed at the call where its revert surfaces.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62757.md
- Original report: https://github.com/pashov/audits/blob/master/team/md/YuzuUSD-security-review_2025-08-28.md
- Synthetic reduction: test/62757-yuzu-nonatomic-updatepool.sol (local reduction)

*Reference: [AuditVault finding 62757](https://github.com/Auditware/AuditVault/blob/main/findings/62757.md)*
