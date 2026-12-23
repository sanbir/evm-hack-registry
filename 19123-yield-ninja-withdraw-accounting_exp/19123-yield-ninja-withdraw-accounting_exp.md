# Yield Ninja withdraw accounting — AuditVault 19123

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19123.md -->
<!-- date: 2022-11 -->

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/arithmetic/precision-loss

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 19123 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/19123-yield-ninja-withdraw-accounting.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

withdraw burns shares but fails to debit the corresponding assets.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/19123-yield-ninja-withdraw-accounting.sol](test/19123-yield-ninja-withdraw-accounting.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Debit the underlying the burned shares are worth, not the share count.** `withdraw` now
computes `r`, the underlying the burned shares are worth (`amount * assets / shares`, taken
before the burn), and subtracts it from `assets` as it burns the shares. Nothing else changes:
same storage layout, same function signature, same line.

```diff
 contract Vulnerable {
-    uint256 public shares = 100; uint256 public assets = 100; function withdraw(uint256 amount) external { shares -= amount; }
+    uint256 public shares = 100; uint256 public assets = 100; function withdraw(uint256 amount) external { uint256 r = amount * assets / shares; shares -= amount; assets -= r; }
 }
```

**Why it stops the exploit.** The attack withdraws 10 shares and reads shares and assets back.
On the original code the shares drop from 100 to 90 but the recorded underlying stays at 100, so
it still counts 10 units that have left. With the fix `r = 10 * 100 / 100 = 10` is debited too,
both values drop to 90, the exploit's check for the stale 100 fails and `success` stays false. In
the real `NYProfitTakingVaultBaseV1.withdraw`, `user.amount` records the underlying a user
deposited, but the code subtracts `_shares` from it; since shares are not 1:1 with the
underlying, the record drifts on every withdrawal, either letting a user withdraw more than they
deposited or leaving them with less.

**Provenance.** Pashov's report recommends replacing `user.amount = user.amount - _shares;` with
`user.amount = user.amount - r;`, where `r = (balance() * _shares) / totalSupply()` is the
underlying paid out for the burned shares
([original report](https://github.com/pashov/audits/blob/master/solo/md/NinjaYielder-security-review.md)).
The 2022 report has no fix log and the reviewed repository is no longer public, so no shipped fix
could be checked. The reduced model never debits the underlying record at all; the patch adds the
recommended debit of `r`, computed before the burn as in the original `withdraw`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/19123-yield-ninja-withdraw-accounting.sol](patch/src/test/19123-yield-ninja-withdraw-accounting.sol);
[test/19123-yield-ninja-withdraw-accounting_patch.sol](test/19123-yield-ninja-withdraw-accounting_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: withdrawing 10 shares leaves shares at 90 but assets at 100 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: shares and assets both drop from 100 to 90; `success` is false |
| `test_patched_withdrawalsKeepAccountingInSync` (functionality) | PASS: withdrawals of 30, 25 and 45 take shares and assets together 100 → 70 → 45 → 0; withdrawing more shares than exist still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the `bug.withdraw(10)` call in
`attack()`, which now debits the underlying along with the shares. The changed line is line 7 of
the same file, in `Vulnerable.withdraw`, marked a few lines above: the contract the exploit
creates has no source view of its own, so the step stays on the call into it.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19123.md
- Original report: https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2022-11-01-Yield Ninja.md
- Synthetic reduction: test/19123-yield-ninja-withdraw-accounting.sol (local reduction)

*Reference: [AuditVault finding 19123](https://github.com/Auditware/AuditVault/blob/main/findings/19123.md)*
