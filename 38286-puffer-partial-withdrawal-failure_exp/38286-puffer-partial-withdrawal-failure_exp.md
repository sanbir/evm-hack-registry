# PufferVault partial withdrawal failure — AuditVault 38286

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38286.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/dos/frozen-funds

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 38286 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/38286-puffer-partial-withdrawal-failure.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

A partial failure returns early and silently leaves later withdrawal requests unhandled.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/38286-puffer-partial-withdrawal-failure.sol](test/38286-puffer-partial-withdrawal-failure.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Revert the whole withdrawal batch when one request fails.** In `withdraw(requests)` the early
`return` on a failing request becomes a revert with a reason string; the rest of the loop, the
storage layout and the interface are unchanged.

```diff
 contract Vulnerable {
-    uint256 public processed; function withdraw(uint256[] calldata requests) external { for (uint256 i; i < requests.length; ++i) { if (requests[i] == 2) return; processed++; } }
+    uint256 public processed; function withdraw(uint256[] calldata requests) external { for (uint256 i; i < requests.length; ++i) { if (requests[i] == 2) revert("withdraw: request failed, whole batch reverted"); processed++; } }
 }
```

**Why it stops the exploit.** The attack submits the batch `[1, 2, 3]`, where request 2 models
the claim that fails. On the original code `withdraw` processes request 1, hits request 2 and
returns normally, so request 3 is dropped without any error and `processed == 1`. With the fix
request 2 reverts the whole call with `withdraw: request failed, whole batch reverted`: request 1's
update is rolled back, `processed` stays `0`, `success` stays `false`, and the caller learns the
batch failed and can resubmit `[1, 3]`.

**Provenance.** Derived. The Immunefi report (#29106 in the Puffer Finance boost, AuditVault
38286) shows no protocol response or fix commit. The report's recommended
`claimWithdrawalsFromLido` rejects an invalid request with `revert InvalidWithdrawal()` instead of
skipping it, and the deployed
[PufferVaultV5 implementation](https://etherscan.io/address/0x3b2fdfdefe919dbcce0bc5ac426097d5523b8afa#code)
claims all Lido requests in one transaction where `lidoWithdrawalAmounts.get` reverts on an
unknown request ID. The patch applies that all-or-nothing rule to the reduced model's loop. The
report's other suggestion, comparing expected and received amounts, has nothing to compare in
this model, which keeps no amounts. Note that the real `PufferVault` never had an early `return`
in this loop; it already reverted on an invalid request. The silent early return is the reduced
model's stand-in for the "partial failure" the report describes.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38286-puffer-partial-withdrawal-failure.sol](patch/src/test/38286-puffer-partial-withdrawal-failure.sol);
[test/38286-puffer-partial-withdrawal-failure_patch.sol](test/38286-puffer-partial-withdrawal-failure_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the batch `[1, 2, 3]` stops at request 2 without an error; `processed == 1`, request 3 is never handled |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `withdraw: request failed, whole batch reverted`; `processed` stays `0`, `success` stays `false` |
| `test_patched_validBatchFullyProcessed` (functionality) | PASS: the valid batch `[1, 3, 4]` is processed in full; `processed == 3` |
| `test_patched_retryWithoutFailedRequest` (functionality) | PASS: `[1, 2, 3]` reverts and changes nothing; the retry `[1, 3]` gives `processed == 2` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `bug.withdraw(requests)` call that
now reverts.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/38286.md
- Original report: 
- Synthetic reduction: test/38286-puffer-partial-withdrawal-failure.sol (local reduction)

*Reference: [AuditVault finding 38286](https://github.com/Auditware/AuditVault/blob/main/findings/38286.md)*
