# Autonomint excess profit withdrawal — AuditVault 45458

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45458.md -->
<!-- date: 2024-11 -->

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/access-control/missing-modifier

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 45458 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/45458-autonomint-excess-profit.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

The cumulative profit value is not consumed, so CDS owners can withdraw it repeatedly.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/45458-autonomint-excess-profit.sol](test/45458-autonomint-excess-profit.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Let each owner use the excess-profit value only once.** `withdrawProfit()` now checks and sets
`excessProfitUsed[msg.sender]` before paying out the excess-profit value, so a second withdrawal
with the same value reverts. The new mapping is appended after `withdrawn`; the existing storage
layout and functions are unchanged (the mapping adds one public getter).

```diff
 contract Vulnerable {
-    uint256 public excessProfitCumulativeValue = 100; uint256 public withdrawn; function withdrawProfit() external { withdrawn += excessProfitCumulativeValue; }
+    uint256 public excessProfitCumulativeValue = 100; uint256 public withdrawn; mapping(address => bool) public excessProfitUsed; function withdrawProfit() external { require(!excessProfitUsed[msg.sender], "excess profit already used"); excessProfitUsed[msg.sender] = true; withdrawn += excessProfitCumulativeValue; }
 }
```

**Why it stops the exploit.** The attack calls `withdrawProfit()` twice with the same value of 100
and needs `withdrawn == 200`. On the patched contract the first call sets `excessProfitUsed` for
the caller and the second call reverts with `excess profit already used`. The revert rolls back the
whole `attack()`, the first withdrawal included, so `withdrawn` stays 0 and `success` stays false.
A different owner can still withdraw once.

**Provenance.** Sherlock's H-5 ([issue 469](https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/469))
recommends that one admin signature, with its `excessProfitCumulativeValue`, can be used only for
one CDS owner's specific deposit index. Autonomint confirmed the issue and Sherlock lists
Autonomint/Blockchain PR #15 as the fix, but that repository is private, so the shipped code could
not be checked. This reduced model has no signature and one deposit per owner, so the patch applies
the recommendation's intent at that level: the value is consumed per owner on first use. In the
real `CDS.withdraw` the equivalent is to bind the signed payload to the owner and deposit index and
reject a reused signature.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45458-autonomint-excess-profit.sol](patch/src/test/45458-autonomint-excess-profit.sol);
[test/45458-autonomint-excess-profit_patch.sol](test/45458-autonomint-excess-profit_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: two withdrawals of the same value, `withdrawn == 200` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `excess profit already used`; `withdrawn` stays 0, `success` false |
| `test_patched_singleWithdrawPerOwnerStillWorks` (functionality) | PASS: alice and bob each withdraw 100 (total 200); alice's second call reverts and pays nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the second `withdrawProfit()`
call in `attack()` (line 19), where the patched check reverts. The changed code is
`Vulnerable.withdrawProfit()` on line 7 of the same file, marked in the source pane; the step
stays on the call because `Vulnerable` is created by the exploit and has no source view of its own.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45458.md
- Original report: https://github.com/sherlock-audit/2024-11-autonomint-judging
- Synthetic reduction: test/45458-autonomint-excess-profit.sol (local reduction)

*Reference: [AuditVault finding 45458](https://github.com/Auditware/AuditVault/blob/main/findings/45458.md)*
