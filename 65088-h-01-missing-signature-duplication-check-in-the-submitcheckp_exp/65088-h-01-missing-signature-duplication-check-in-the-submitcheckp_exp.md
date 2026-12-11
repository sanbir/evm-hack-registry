# Recall — [H-01] Missing signature duplication check in submitCheckpoint

> **Vulnerability classes:** severity/high · platform/code4rena · sector/staking · sector/governance
>
> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork, no RPC.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65088-h-01-missing-signature-duplication-check-in-the-submitcheckp.md -->
<!-- date: 2025-02 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/poc` · `severity/high` · protocol Recall

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Single weight-6 validator forges majority quorum by repeating itself in signatories[] |
| **Protocol** | [Recall](https://code4rena.com/reports/2025-02-recall) (IPC / subnet actor) |
| **Finding** | Code4rena 2025-02-recall · #65088 |
| **Report** | [2025-02-recall](https://code4rena.com/reports/2025-02-recall) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65088-h-01-missing-signature-duplication-check-in-the-submitcheckp.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

Single weight-6 validator forges majority quorum by repeating itself in signatories[]

---

## The vulnerable code

```solidity
weight = weight + weights[i]; // @> VULN: no dedup
```

**Fix:** Require unique/sorted signatories (or a seen-set) before accumulating weight.

---

## Root cause

See vulnerable line above. Reduced synthetic preserves the blamed statement verbatim (`@> VULN`).

---

## Preconditions

- Audited Recall / IPC contracts at contest commit `ab5f90b9`.
- Attack path as described in the Code4rena report.

---

## Attack walkthrough

1. Deploy the synthetic vulnerable surface.
2. Execute the attack in `Exploit.run()`.
3. Assert the report's concrete harm (funds / liveness / forged consensus).

---

## Diagrams

```mermaid
flowchart TD
    A["Attacker crafts inputs"] --> B["Vulnerable function executes"]
    B --> C{"Bug condition?"}
    C -- "yes" --> D["HARM: Single weight-6 validator forges majority quorum by repeating itself in signatories[]"]
    C -- "no" --> E["Would be safe if fixed"]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable
    participant S as State
    A->>V: trigger
    V->>S: bad update
    Note over V: @> VULN line
    S-->>A: harm realized
```

## Remediation

Require unique/sorted signatories (or a seen-set) before accumulating weight.

---

## Fix

**Require strictly ascending signatories before summing their weight.** `submitCheckpoint` now
walks `signatories[]` first and reverts unless every address is greater than the one before it,
so a validator can appear at most once. Storage layout and the external interface are unchanged.
This is the fix IPC shipped in `validateActiveQuorumSignatures`, the function Recall's
checkpointing facet inherits ([consensus-shipyard/ipc PR #1338](https://github.com/consensus-shipyard/ipc/pull/1338)).

```diff
     function submitCheckpoint(address[] memory signatories, bytes[] memory /*signatures*/) external {
         uint256 n = signatories.length;
         require(n > 0, "empty");
+        // FIX: signatories must be strictly ascending, so no validator can appear twice
+        for (uint256 i = 1; i < n; ) {
+            require(signatories[i] >= signatories[i - 1], "SignatureAddressesNotSorted");
+            require(signatories[i] != signatories[i - 1], "DuplicateValidatorSignaturesFound");
+            unchecked {
+                ++i;
+            }
+        }
         // getTotalPowerOfValidators — reverts if any signatory not active
 ...
         for (uint256 i; i < n; ) {
             // signature would be recovered to signatories[i] here
-            weight = weight + weights[i]; // @> VULN: no dedup — same validator weight can be summed many times
-            // FIX: require sorted unique signatories (or seen[signatory] set) before adding weight
+            weight = weight + weights[i]; // each validator counted once: duplicates rejected above
             unchecked {
```

**Why it stops the exploit.** The attack lists the weight-6 validator `0xA11CE` nine times so the
weight loop sums 6 × 9 = 54, above the 51 threshold. With the fix, the second entry equals the
first, so the call reverts with `DuplicateValidatorSignaturesFound` before any weight is read.
No checkpoint is accepted: `lastCheckpointAccepted` stays `false` and `acceptedWeight` stays 0.
Honest signers only have to list their addresses in ascending order.

**Provenance.** The Code4rena report recommends making sure each validator address appears only
once in the signatories array; Recall confirmed the finding, but the report links no fix.
IPC (the codebase Recall's subnet contracts come from) fixed the same check in PR #1338, merged
2025-05-14: `validateActiveQuorumSignatures` reverts with `SignatureAddressesNotSorted` or
`DuplicateValidatorSignaturesFound` unless the signatories are strictly ascending. The patch adds
that loop to the PoC's reduced `submitCheckpoint`, which stands in for
`validateActiveQuorumSignatures`; the custom errors become `require` strings to match the
synthetic file.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65088-h-01-missing-signature-duplication-check-in-the-submitcheckp.sol](patch/src/test/65088-h-01-missing-signature-duplication-check-in-the-submitcheckp.sol);
[test/65088-h-01-missing-signature-duplication-check-in-the-submitcheckp_patch.sol](test/65088-h-01-missing-signature-duplication-check-in-the-submitcheckp_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: one validator listed 9 times, checkpoint accepted with weight 54 ≥ 51 and 1 unique signer |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `DuplicateValidatorSignaturesFound`; no checkpoint accepted, accepted weight 0 |
| `test_patched_honestMajorityAccepted` (functionality) | PASS: 5 distinct validators in ascending order are accepted with their true weight 54 |
| `test_patched_rejectsUnsortedAndMinority` (functionality) | PASS: an unsorted list reverts with `SignatureAddressesNotSorted`; a lone validator (6) and a sorted minority (50) revert with `WeightsSumLessThanThreshold` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the duplicate check that now reverts.

---

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65088-h-01-missing-signature-duplication-check-in-the-submitcheckp.md)
- [Code4rena report 2025-02-recall](https://code4rena.com/reports/2025-02-recall)
- Reduced source: [code-423n4/2025-02-recall@ab5f90b9](https://github.com/code-423n4/2025-02-recall/tree/ab5f90b9b0322016ecce6dd71c528a935544bec5)
