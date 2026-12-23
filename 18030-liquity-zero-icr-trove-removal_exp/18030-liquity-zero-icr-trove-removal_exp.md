# Liquity — zero-ICR reinsertion strands a trove

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18030-troves-can-be-improperly-removed-under-certain-circumstances.md -->
<!-- date: 2021-09 -->

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/logic/state-update · vuln/dos/frozen-funds

> **Reproduction:** Fully local synthetic; run [forge test](.) and inspect [output.txt](output.txt). The Playground bundle replays the same 18030-liquity-zero-icr-trove-removal invariant.

## Key info

| Field | Value |
| --- | --- |
| Loss | A trove remains recorded by the manager but collateral operations revert |
| Vulnerable contract | SortedTroves (reconstructed) |
| Attacker EOA | 0x1111111111111111111111111111111111111111 (synthetic caller) |
| Attack contract | [Exploit](test/18030-liquity-zero-icr-trove-removal.sol) |
| Attack tx | Local `Exploit.run()` call (no historical transaction) |
| Chain · block · date | Ethereum · local stub 0x1181d03 · 2021-09 |
| Compiler | Solidity 0.8.35 (pragma ^0.8.24) |
| Bug class | vuln/logic/wrong-condition · vuln/logic/state-update · vuln/dos/frozen-funds |

## TL;DR

SortedTroves removes a node and only reinserts it for a positive ICR. A zero-ICR update leaves TroveManager's existence belief inconsistent, so addCollateral and other calls revert.

## Background

AuditVault finding [18030-liquity-zero-icr-trove-removal](https://github.com/Auditware/AuditVault/blob/main/findings/18030-troves-can-be-improperly-removed-under-certain-circumstances.md) is an audit-time issue rather than a historical exploit. This write-up reduces the report to one state transition and keeps the claimed harm assertion executable offline.

## The vulnerable code

The minimized source is explicitly marked **RECONSTRUCTED** and preserves the report's blamed operation with an `@> VULN` marker in [test/18030-liquity-zero-icr-trove-removal.sol](test/18030-liquity-zero-icr-trove-removal.sol). It is byte-identical to the Playground synthetic source. No verified production source was available in this local checkout.

## Root cause

The zero-ICR branch omits reinsertion while other protocol state still assumes the trove is in the sorted list.

## Preconditions

The affected protocol path is deployed; the attacker can reach the public operation described in the report. The synthetic removes unrelated integrations while preserving the state and authorization assumptions required for the finding.

## Attack walkthrough

1. Open the trove, reInsert with ICR=0, and catch addCollateral reverting because contains[id] is false.
2. The `run()` method requires the broken invariant and sets `confirmed`; the Forge trace records a passing test at [output.txt:355](output.txt).
3. The remediation is to validate the accounting/state transition before accepting the external call or to consume the one-time state.

## Diagrams

```mermaid
flowchart TD
    A["Attacker invokes public path"] --> B["Vulnerable state transition"]
    B --> C["Inconsistent accounting or revert"]
    C --> D["Reported protocol harm"]
```

## Remediation

Validate external addresses and returned balances before updating state, and make each one-time transition explicit. Add invariant tests covering zero/deflationary/epoch-boundary inputs.

## Fix

**Make reInsert revert on a zero ICR and always reinsert the trove.** `SortedTroves.reInsert`
no longer reinserts the node only when `_newICR > 0`: it requires a positive ICR and then always
puts the node back. Nothing else changes (same storage, same interface). This is the fix Liquity
shipped for this finding ([liquity/dev commit df289a9](https://github.com/liquity/dev/commit/df289a9a239d04d3306fde4f9c42db0895f1b723)),
with the same revert message.

```diff
     function reInsert(address _id, uint256 _newICR, uint256, address, address) external {
         require(contains[_id], "missing");
         contains[_id] = false;
-        if (_newICR > 0) {
-            contains[_id] = true;
-        }
-        // @> VULN: an ICR of zero removes the node but does not reinsert it.
+        require(_newICR > 0, "SortedTroves: ICR must be positive"); // FIX: a zero ICR reverts
+        contains[_id] = true;
+        // FIX (Liquity commit df289a9): the node is always reinserted, so a removed trove can no
+        // longer stay out of the list while TroveManager still believes it exists.
     }
```

**Why it stops the exploit.** The harm needs `reInsert(trove, 0, …)` to succeed: it removes the
node and skips the reinsert, so the list forgets a trove the manager still tracks and
`addCollateral` reverts with `sorted trove missing`. With the fix that call reverts with
`SortedTroves: ICR must be positive`, and the removal is rolled back with it. The run reverts,
`confirmed` stays false, and on the same state the trove stays in the list and `addCollateral`
succeeds.

**Provenance.** Trail of Bits (TOB-LQT-013) recommended that no trove be (re-)inserted with
ICR = 0. Liquity's commit df289a9 replaced the conditional reinsert with
`require(_newICR > 0, "SortedTroves: ICR must be positive")` and an unconditional `_insert`; the
report's Appendix G (Fix Log) marks the finding Fixed with that commit. The patch applies the same
change to this reduced `SortedTroves`, with the `require` after the removal as in the commit.
Liquity later also moved the sorted list to the price-independent nominal ICR (NICR) and kept the
same check; that refactor is outside this reduced model. The generic Remediation section above
does not describe this fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/18030-liquity-zero-icr-trove-removal.sol](patch/src/test/18030-liquity-zero-icr-trove-removal.sol);
[test/18030-liquity-zero-icr-trove-removal_patch.sol](test/18030-liquity-zero-icr-trove-removal_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reproduces_audit_harm` (control, original code) | PASS: the zero-ICR `reInsert` drops the trove, `addCollateral` reverts, `confirmed` is set |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `SortedTroves: ICR must be positive`; nothing confirmed or blocked; on the same state the trove stays listed and `addCollateral` succeeds |
| `test_patched_reInsertWithPositiveIcrKeepsTrove` (functionality) | PASS: `reInsert` with ICR 150% and with ICR 1 keeps the trove, `addColl` works, `reInsert` of an unknown id still reverts with `missing` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed list. "Go to the fix" stops on the exploit's `reInsert` call that now
reverts; the `require` it hits is line 14 of the same file, marked as added (`SortedTroves` is
created by the exploit and has no source view of its own).

## How to reproduce

```bash
cd 18030-liquity-zero-icr-trove-removal_exp
forge test -vvv
```

The browser replay uses `scripts/poc-configs/18030-liquity-zero-icr-trove-removal.mjs` and the same local-deploy `Exploit` contract.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/18030-troves-can-be-improperly-removed-under-certain-circumstances.md)
- [Trail of Bits report](https://github.com/trailofbits/publications/blob/master/reviews/Liquity.pdf)
- Reduced local source: [test/18030-liquity-zero-icr-trove-removal.sol](test/18030-liquity-zero-icr-trove-removal.sol)
- Forge regression: [test/18030-liquity-zero-icr-trove-removal_exp.sol](test/18030-liquity-zero-icr-trove-removal_exp.sol)

