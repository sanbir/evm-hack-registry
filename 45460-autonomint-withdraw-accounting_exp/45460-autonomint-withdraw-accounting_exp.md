# Autonomint withdrawUser deduction — AuditVault 45460

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45460.md -->
<!-- date: 2024-11 -->

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/arithmetic/precision-loss

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 45460 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/45460-autonomint-withdraw-accounting.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

withdrawUser deducts one tenth of the user’s deposit instead of the full amount.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/45460-autonomint-withdraw-accounting.sol](test/45460-autonomint-withdraw-accounting.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Deduct the user's whole remaining deposit from the CDS total on withdrawal.** `withdrawUser` now
subtracts the withdrawing user's full remaining deposit (`amount`) from `totalCdsDepositedAmount`
instead of a fraction of it (`amount / 10`). Nothing else changes: same storage layout, same
function signature, same line.

```diff
 contract Vulnerable {
-    uint256 public totalCdsDepositedAmount = 100; function withdrawUser(uint256 amount) external { totalCdsDepositedAmount -= amount / 10; }
+    uint256 public totalCdsDepositedAmount = 100; function withdrawUser(uint256 amount) external { totalCdsDepositedAmount -= amount; }
 }
```

**Why it stops the exploit.** The attack withdraws a 10-unit deposit and reads the total back. On
the original code the total drops by only `10 / 10 = 1`, from 100 to 99, so it still counts 9 units
that have left the pool. With the fix the total drops by the full 10, to 90, the exploit's check for
the buggy 99 fails and `success` stays false. In the real protocol the under-deduction comes from
`CDSLib::withdrawUser` subtracting `depositedAmount - liquidationAmount`, where `liquidationAmount`
is the part of the deposit still *available* for liquidations, not the part already used; the
inflated `omniChainData.totalCdsDepositedAmount` then skews the CDS cumulative value and the amounts
later withdrawers receive.

**Provenance.** The finding's recommended mitigation is
`totalCdsDepositedAmount -= depositedAmount - (initialLiquidationAmount - liquidationAmount)`:
deduct what is left of the deposit after the share consumed by liquidations
([Sherlock issue #563](https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/563)).
The issue links Autonomint's fix PR (`Autonomint/Blockchain#15`), but that repository is private,
so the shipped code could not be checked. The reduced model has no liquidation state, so the
user's remaining deposit is `amount` and the recommendation reduces to deducting `amount`; the
patch implements that.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45460-autonomint-withdraw-accounting.sol](patch/src/test/45460-autonomint-withdraw-accounting.sol);
[test/45460-autonomint-withdraw-accounting_patch.sol](test/45460-autonomint-withdraw-accounting_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: withdrawing 10 lowers the total only from 100 to 99 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the total drops from 100 to 90; `success` is false |
| `test_patched_withdrawalsKeepTotalInSync` (functionality) | PASS: withdrawals of 30, 25 and 45 take the total 100 → 70 → 45 → 0; withdrawing more than is recorded still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the `bug.withdrawUser(10)` call in
`attack()`; the fixed line it runs is `withdrawUser` on line 7 of the same file (marked +), shown
through the call because the created `Vulnerable` instance has no source view of its own.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45460.md
- Original report: https://github.com/sherlock-audit/2024-11-autonomint-judging
- Synthetic reduction: test/45460-autonomint-withdraw-accounting.sol (local reduction)

*Reference: [AuditVault finding 45460](https://github.com/Auditware/AuditVault/blob/main/findings/45460.md)*
