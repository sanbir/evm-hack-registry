# Remora — div-before-mul in `FiveFiftyRule::_updateEntityAllowance` exceeds caps

> **Vulnerability classes:** vuln/arithmetic/division-before-multiply · vuln/arithmetic/precision-loss

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63780-divide-before-multiply-loses-precision-in-fivefiftyrule-upda_exp.sol](test/63780-divide-before-multiply-loses-precision-in-fivefiftyrule-upda_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63780-divide-before-multiply-loses-precision-in-fivefiftyrule-upda.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/cyfrin` · `has/github` · `has/poc` · `severity/high` · `sector/token` · genome: `division-before-multiply` · `precision-loss` · `indirect-loss` · `integer-bounds`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — when reducing entity allowance (`add == false`), truncated math leaves residual allowance too high so look-through exposure can exceed the catalyst cap |
| **Protocol** | [Remora Dynamic Tokens](https://github.com/remora-projects/remora-dynamic-tokens) |
| **Vulnerable code** | `FiveFiftyRule._updateEntityAllowance` — `(DENOM / equity) * amount` |
| **Bug class** | Division before multiplication / precision loss |
| **Finding** | Cyfrin — Remora Dynamic Tokens v2.1, 2025-10-22 · #63780 · reporter **0xStalin** |
| **Report** | [Cyfrin Remora report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-22-cyfrin-remora-dynamic-tokens-v2.1.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63780-divide-before-multiply-loses-precision-in-fivefiftyrule-upda.md) |
| **Status** | Fixed at commit `de9a89a`. Local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Allowance updates use `(REMORA_PERCENT_DENOMINATOR / equity) * amount`.
2. Integer division truncates first → delta is **smaller** than `DENOM * amount / equity`.
3. On the reduce path, allowance shrinks too little.
4. Entity + catalyst look-through exposure exceeds the configured cap.
5. HARM: `exposure > capAmountMicros` after entity/catalyst receives.

---

## The vulnerable code

```solidity
uint256 delta = (REMORA_PERCENT_DENOMINATOR / aData.equity) * amount; // @> VULN
```

**Fix:** `REMORA_PERCENT_DENOMINATOR * amount / aData.equity`.

---

## Root cause

Solidity integer division truncates toward zero. Dividing the large denominator by equity first collapses precision before scaling by `amount`.

---

## Preconditions

- Entity with non-divisor-friendly `equity` (e.g. 333_334).
- Entity and catalyst both hold balances after allowance updates.

---

## Attack walkthrough

1. Create entity with equity 333_334 and a correctly computed initial allowance.
2. Entity receives 1_500_000 tokens → allowance reduced by truncated delta.
3. Catalyst holds 700_000 directly.
4. Look-through exposure exceeds the 10% cap.

---

## Diagrams

```mermaid
flowchart LR
    BAD["DENOM / equity * amount"] --> SMALL["Truncated delta"]
    SMALL --> HIGH["Allowance too high"]
    HIGH --> CAP["exposure exceeds cap"]
    GOOD["DENOM * amount / equity"] --> OK["Correct residual"]
```

---

## Impact

Investors who both buy individually and via an entity can exceed the five-fifty / individual concentration cap — a compliance invariant break with economic over-exposure.

---

## Fix

**Multiply by the denominator before dividing by equity in the allowance update.** `_updateEntityAllowance`
computes the allowance delta as `REMORA_PERCENT_DENOMINATOR * amount / equity` (cast to `uint256`
first) instead of `(REMORA_PERCENT_DENOMINATOR / equity) * amount`. That one expression is the
change, plus two comments; the storage layout, the interface and the `buggyDelta` / `correctDelta`
helpers the PoC compares against are unchanged.

```diff
     function _updateEntityAllowance(address entity, uint64 amount, bool add) internal {
         EntityData storage aData = entityData[entity];
-        // FIX: uint256 delta = uint256(REMORA_PERCENT_DENOMINATOR) * amount / aData.equity;
-        uint256 delta = (REMORA_PERCENT_DENOMINATOR / aData.equity) * amount; // @> VULN: divide before multiply truncates
+        // was: (REMORA_PERCENT_DENOMINATOR / aData.equity) * amount, which truncated before scaling
+        uint256 delta = uint256(REMORA_PERCENT_DENOMINATOR) * amount / aData.equity; // FIX: multiply before dividing
         if (add) {
             aData.allowance += uint64(delta);
         } else {
-            // reduce remaining allowance by too little due to truncation
+            // reduce remaining allowance by the full, untruncated delta
             if (delta > aData.allowance) delta = aData.allowance;
             aData.allowance -= uint64(delta);
         }
```

**Why it stops the exploit.** With equity 333_334, the vulnerable order computes
`1_000_000 / 333_334 = 2` first, so a 1_500_000-token entity buy takes only 3_000_000 off the
allowance. The patched order takes 1_000_000 * 1_500_000 / 333_334 = 4_499_991, and the
residual allowance is 2_999_989_500_020 instead of 2_999_991_000_011 (1_499_991 lower). The
run's final check, that the remaining allowance is higher than the correct residual, now
fails: `run()` reverts with `allowance not inflated vs correct math` and nothing is recorded.
The PoC's look-through exposure check (`exposure > cap`) is computed from the two balances
alone, so it does not depend on this bug; what the fix removes is the extra allowance that, in
Remora's `FiveFiftyRule`, lets the entity buy past the catalyst's cap.

**Provenance.** Cyfrin recommends reordering the operators. Remora fixed it in commit
[de9a89a](https://github.com/remora-projects/remora-dynamic-tokens/commit/de9a89a5eca6a5c9089bc07904662b8a64556dea),
which Cyfrin verified as "first multiply then divide". That repository is not public, so the
commit's diff could not be read; the patch applies the reorder Cyfrin describes to the one
vulnerable line of this PoC's `FiveFiftyRule`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63780-divide-before-multiply-loses-precision-in-fivefiftyrule-upda.sol](patch/src/test/63780-divide-before-multiply-loses-precision-in-fivefiftyrule-upda.sol);
[test/63780-divide-before-multiply-loses-precision-in-fivefiftyrule-upda_patch.sol](test/63780-divide-before-multiply-loses-precision-in-fivefiftyrule-upda_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: delta 3_000_000, residual allowance 2_999_991_000_011 (1_499_991 above the correct 2_999_989_500_020); exposure 1_200_001_000_000 > cap 1_000_000_000_000 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `allowance not inflated vs correct math`; replaying the steps leaves the correct residual 2_999_989_500_020 |
| `test_patched_entityAllowanceReducedExactly` (functionality) | PASS: 25% equity reduces by 4 * amount as before, 1/3 equity by 2_249_995 per 750_000 buy, repeated buys add up, an oversized buy clamps the allowance to 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed rule. "Go to the fix" stops on the reordered delta in `_updateEntityAllowance`.

---

## Sources

- [AuditVault finding #63780](https://github.com/Auditware/AuditVault/blob/main/findings/63780-divide-before-multiply-loses-precision-in-fivefiftyrule-upda.md)
- [Cyfrin Remora Dynamic Tokens v2.1](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-22-cyfrin-remora-dynamic-tokens-v2.1.md)
- Fix: [remora-dynamic-tokens@de9a89a](https://github.com/remora-projects/remora-dynamic-tokens/commit/de9a89a5eca6a5c9089bc07904662b8a64556dea)
