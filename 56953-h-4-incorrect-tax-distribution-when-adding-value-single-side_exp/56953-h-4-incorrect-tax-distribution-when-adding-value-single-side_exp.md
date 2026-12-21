# Burve — Incorrect tax distribution when adding value single-sided

> **Vulnerability classes:** fee-accounting · reward-accounting · logic/fee-calculation

> **Reproduction:** self-contained Foundry PoC, offline, forge-std only.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56953-h-4-incorrect-tax-distribution-when-adding-value-single-side.md -->
<!-- date: 2025-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — single-sided tax diluted; existing LPs underpaid; excess stuck |
| **Protocol** | Burve Closure / ValueFacet |
| **Vulnerable code** | `valueStaked += value` before `addEarnings(tax)` |
| **Bug class** | Order-of-operations in reward index update |
| **Finding** | Sherlock 2025-04-burve · #56953 · H-4 · future et al. |
| **Report** | [sherlock-audit/2025-04-burve-judging](https://github.com/sherlock-audit/2025-04-burve-judging) |
| **Fix** | [itos-finance/Burve#76](https://github.com/itos-finance/Burve/pull/76) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Single-sided adds charge a tax meant for existing LPs.
2. `valueStaked` is incremented **before** tax is written into `earningsPerValueX128`.
3. New LP is already in the denominator and captures part of their own tax.
4. **HARM:** material dilution of Alice's fair tax share (Bob accrues > 0 of own tax).

---

## The vulnerable code

```solidity
valueOf[recipient] += value;
valueStaked += value; // @> VULN: updated BEFORE tax distribution
_addEarnings(tax);
// ...
earningsPerValueX128 += (tax << 128) / valueStaked; // @> VULN: includes new LP
```

**Fix:** distribute tax against previous `valueStaked`, then increment.

---

## Attack walkthrough

1. Seed + Alice stake 200e18 total; Alice holds 100% of prior stake.
2. Bob single-sides 500e18 with 1% tax (5e18).
3. Index uses denom 700e18 → Alice gets ~200/700 of tax; Bob accrues the rest.
4. **HARM:** Alice diluted by more than half of the tax she should fully receive.

## Diagrams

```mermaid
sequenceDiagram
    participant Alice
    participant Closure
    participant Bob

    Alice->>Closure: seed + addValue 200e18
    Bob->>Closure: addValueSingle 500e18 + tax 5e18
    Note over Closure: valueStaked updated first
    Note over Closure: tax index uses new denom
    Alice->>Closure: collectEarnings
    Note over Alice: underpaid vs full tax
```

## Impact

Uneven fee distribution; disincentive to provide value; excess fee accounting stuck.

## Sources

- [AuditVault finding #56953](https://github.com/Auditware/AuditVault/blob/main/findings/56953-h-4-incorrect-tax-distribution-when-adding-value-single-side.md)
- [Sherlock issue #196](https://github.com/sherlock-audit/2025-04-burve-judging/issues/196)
- Source: `sherlock-audit/2025-04-burve@44cba36` Closure.sol

## Fix

**Distribute the single-sided tax against previous `valueStaked`, then credit the new stake.** `addValueSingle` now calls `_addEarnings(tax)` while `valueStaked` is still the prior total, then harvests the recipient and only afterwards increments `valueOf` and `valueStaked`. Storage layout and the external interface are unchanged. This is the ordering Burve shipped ([commit 3e12059](https://github.com/itos-finance/Burve/commit/3e12059ea14291f0de1c739833905c4543dbebe7)): `finalize()` adds earnings first when value is being added, then increments `valueStaked`.

```diff
     function addValueSingle(address recipient, uint256 value) external returns (uint256 tax) {
         tax = (value * taxBps) / 10_000;
         uint256 required = value + tax;
         token.transferFrom(msg.sender, address(this), required);
 
+        // FIX: addEarnings(tax) first using previous valueStaked, THEN harvest and stake.
+        // Matches Burve finalize(): earnings go to everyone still in the pool, then value is updated.
+        _addEarnings(tax);
+        taxHeld += tax;
+
         _harvest(recipient);
 
-        // --- order matches the bug: stake first, then distribute tax ---
         valueOf[recipient] += value;
-        valueStaked += value; // @> VULN: valueStaked updated BEFORE tax distribution
-        // FIX: addEarnings(tax) first using previous valueStaked, THEN valueStaked += value
-
-        _addEarnings(tax); // dilutes because new staker is already in denominator
-        taxHeld += tax;
+        valueStaked += value;
     }
```

**Why it stops the exploit.** Alice still seeds and stakes 200e18, and Bob still single-sides 500e18 with a 5e18 tax. `_addEarnings` now runs while `valueStaked` is 200e18, so the index rises by `(5e18 << 128) / 200e18`. Bob is harvested only after that update, while his `valueOf` is still 0, and checkpoints at the post-tax index. His pending share of this tax is 0, so `run()` reverts at `require(bobGot > 0, "bob wrongly accrued own tax share")`. Alice is owed 4999999999999999999 of the 5e18 tax (1 wei of index rounding stays in `taxHeld`). On the original code Alice's pending share was 1428571428571428571 and Bob accrued 3571428571428571428 of his own tax.

**Provenance.** Sherlock issue 196 recommended adding the tax according to previous `valueStaked`. Burve shipped that ordering in commit `3e12059` ([PR 83](https://github.com/itos-finance/Burve/pull/83)): `ClosureImpl.finalize` distributes earnings first on a positive value change, then updates `valueStaked`; `Store.assets().add` still checkpoints the recipient after earnings and before crediting the new value. This PoC folds Closure and the asset book into one contract, so the patch applies the same order inside `addValueSingle`. The Key info **Fix** row still names [PR 76](https://github.com/itos-finance/Burve/pull/76); that earlier extract (`b1dc2aa`) was closed as already included elsewhere. Sherlock later recorded PR 83 as the protocol fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56953-h-4-incorrect-tax-distribution-when-adding-value-single-side.sol](patch/src/test/56953-h-4-incorrect-tax-distribution-when-adding-value-single-side.sol); [test/56953-h-4-incorrect-tax-distribution-when-adding-value-single-side_patch.sol](test/56953-h-4-incorrect-tax-distribution-when-adding-value-single-side_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: Alice pending tax 1428571428571428571 of 5e18; Bob accrues 3571428571428571428 of his own tax |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `bob wrongly accrued own tax share`; the same deposit path then pays Alice 4999999999999999999 and Bob 0 |
| `test_patched_taxAndStakeStillWork` (functionality) | PASS: seed and `addValue` still credit stake; a 500e18 single-sided add charges 5e18 tax, Alice can collect 4999999999999999999, Bob collects 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Closure. "Go to the fix" stops on `_addEarnings(tax)` while `valueStaked` is still 200e18.
