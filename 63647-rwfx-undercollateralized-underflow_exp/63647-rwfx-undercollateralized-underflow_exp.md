# RWf(x) undercollateralized underflow — AuditVault 63647

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63647.md -->
<!-- date: 2025-08 -->

> **Vulnerability classes:** vuln/arithmetic/underflow · vuln/logic/liquidation-logic

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 63647 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/63647-rwfx-undercollateralized-underflow.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

loadSwapState subtracts debt from collateral without handling an undercollateralized system.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/63647-rwfx-undercollateralized-underflow.sol](test/63647-rwfx-undercollateralized-underflow.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Value the x side at 0 when debt reaches the collateral instead of underflowing.**
`loadSwapState` (the model of the `xNav` calculation in `Treasury._loadSwapState`) now returns 0
when `collateral <= debt` and only subtracts otherwise. Nothing else changes: same storage layout,
same function signature, same line.

```diff
 contract Vulnerable {
-    uint256 public collateral = 1; uint256 public debt = 2; function loadSwapState() external view returns (uint256) { return collateral - debt; }
+    uint256 public collateral = 1; uint256 public debt = 2; function loadSwapState() external view returns (uint256) { if (collateral <= debt) return 0; return collateral - debt; }
 }
```

**Why it stops the exploit.** In the real Treasury, `xNav = (baseSupply * baseNav - fSupply * fNav) / xSupply`
underflows as soon as the system is undercollateralized, so every transaction that loads the swap
state reverts, including `mintXToken` and `addBaseToken`, the operations that would raise the
collateral ratio again. The model holds `collateral = 1` and `debt = 2`: on the original code
`loadSwapState()` reverts with an arithmetic underflow and the exploit records the denial of
service (`success = true`). With the fix the same call returns 0 (the x side is worth nothing while
debt covers all collateral), the call succeeds and `success` stays false. A healthy system is
unaffected: with collateral 5 and debt 2 the function still returns 3.

**Provenance.** Pashov Audit Group's H-01 recommends computing the two sides separately and setting
`xNav = 0` when `baseSupplyNav <= fSupplyNav`, plus a `redeem()` branch that pays fToken holders
pro rata while `xNav == 0`
([report](https://github.com/pashov/audits/blob/master/team/md/RWf(x)-security-review_2025-08-20.md)).
The report marks the finding Resolved and names a fixes-review commit (`80c514e`) in the protocol's
`fx-contracts` repository, which is not public, so the shipped code could not be checked. The
reduced model has no `redeem()`, supplies or navs, so the patch applies the `xNav` clamp only.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63647-rwfx-undercollateralized-underflow.sol](patch/src/test/63647-rwfx-undercollateralized-underflow.sol);
[test/63647-rwfx-undercollateralized-underflow_patch.sol](test/63647-rwfx-undercollateralized-underflow_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `loadSwapState()` reverts with collateral 1 and debt 2, `success` is true |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `loadSwapState()` returns 0, `success` is false |
| `test_patched_healthyAndBoundaryStates` (functionality) | PASS: collateral 5 / debt 2 returns 3 as before; exactly collateralized (2 / 2) returns 0; 1e30 / 4e29 returns 6e29 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. The changed line is `Vulnerable` line 7 in the same file
(marked in "View the fix"). The Playground has no source view for the `Vulnerable` instance the
exploit creates, so "Go to the fix" stops on the `loadSwapState()` call in `attack()`, where that
check runs: the call now returns 0 instead of reverting.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/63647.md
- Original report: https://github.com/pashov/audits/blob/master/team/md/RWf(x)-security-review_2025-08-20.md
- Synthetic reduction: test/63647-rwfx-undercollateralized-underflow.sol (local reduction)

*Reference: [AuditVault finding 63647](https://github.com/Auditware/AuditVault/blob/main/findings/63647.md)*
