# Burve: removeValueSingle computes the fee from a return variable that is still zero

> **Vulnerability classes:** `vuln/logic/fee-calculation` · `vuln/logic/incorrect-order-of-operations`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56955-h-6-fee-bypass-in-valuefacetremovevaluesingle-sherlock-burve.md -->
<!-- date: 2025-04 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/sherlock` · `has/github` · `has/poc` · `severity/high` · `sector/dex` · genome: `fee-accounting` · `fee-calculation` · `use-reentrancy-guard` · `variant` · `math-is-safe`

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 of protocol fee. The withdrawer is paid 1000 of a 1000 removal and earnings stay 0 |
| **Vulnerable contract** | `ValueFacet.removeValueSingle` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-04 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `realTax` multiplies the named return `removedBalance` before it is assigned |

## TL;DR

`removeValueSingle` returns `removedBalance`. That local is 0 until the function assigns it. The fee line multiplies `removedBalance` by `nominalTax` and divides by `removedNominal`, so `realTax` is 0. A removal of 1000 with a nominal tax of 100 pays the caller 1000 and adds 0 to earnings. Using `realRemoved` in the numerator keeps 100 and pays 900.

## Background

Sherlock's April 2025 Burve contest, H-6, issue 311, reported by v1c7 and many others. The closure returns `(removedNominal, nominalTax)`. The facet converts nominal units to real tokens, then prorates the fee. The prorate reads the return variable instead of `realRemoved`. The team fixed it in `itos-finance/Burve` commit `ca58c88be97e8f3f7a4617b171377d77fca52cdc` by substituting `realRemoved`.

## The vulnerable code

```solidity
uint256 realRemoved = removedNominal;
// @> VULN: removedBalance is still 0 here, so realTax is always 0
uint256 realTax = FullMath.mulDiv(removedBalance, nominalTax, removedNominal);
closure.addEarnings(vid, realTax);
removedBalance = realRemoved - realTax;
```

The report's fix:

```diff
- uint256 realTax = FullMath.mulDiv(removedBalance, nominalTax, removedNominal);
+ uint256 realTax = FullMath.mulDiv(realRemoved, nominalTax, removedNominal);
```

## Root cause

In Solidity a named return is a zero-initialized local. It is in scope for the whole function, so the compiler accepts the read. The assignment that gives it a meaning happens two lines later.

## Preconditions

- `closure.removeValueSingle` returns removed nominal 1000 and nominal tax 100. The adjustor is 1:1, so real removed is 1000.
- The facet holds 1000 of the token. `minReceive` is 0, so the slippage check does not reject the gross payout.

## Attack walkthrough

1. The fair fee is `1000 * 100 / 1000 = 100`.
2. `removeValueSingle` computes `realTax` from `removedBalance`, which is 0.
3. Earnings stay 0. The caller is transferred 1000.
4. The control multiplies `realRemoved` and pays 900, leaving 100 in the facet and 100 in earnings.

## Diagrams

```mermaid
flowchart TD
    A["Closure returns 1000 removed and 100 tax"] --> B["realRemoved is 1000"]
    B --> C["VULN realTax multiplies removedBalance"]
    C --> D["removedBalance is still 0 so the fee is 0"]
    D --> E["Caller receives 1000 and earnings stay 0"]
    B --> F["Control multiplies realRemoved"]
    F --> G["Caller receives 900 and earnings are 100"]
```

## Impact

The withdrawer receives 1000 tokens. The protocol's earnings counter stays 0. The intended 10% fee, 100 tokens, is not retained. Every single-token removal on this path skips the fee the same way, which is the impact stated in issue 311.

## Remediation

Pass `realRemoved` as the first argument of `mulDiv`, then set `removedBalance = realRemoved - realTax`.

## Fix

**Compute realTax from realRemoved instead of the unassigned return.** `removeValueSingle` now prorates the fee with `FullMath.mulDiv(realRemoved, nominalTax, removedNominal)`. `realRemoved` is assigned on the previous line, so a 1000 removal with a nominal tax of 100 records 100 of earnings and pays the caller 900. Storage layout and the external interface are unchanged. This is the fix Burve shipped ([commit ca58c88](https://github.com/itos-finance/Burve/commit/ca58c88be97e8f3f7a4617b171377d77fca52cdc)).

```diff
         uint256 realRemoved = removedNominal;
-        // @> VULN: removedBalance is still 0 here, so realTax is always 0
-        uint256 realTax = FullMath.mulDiv(removedBalance, nominalTax, removedNominal);
+        // FIX: prorate the fee from realRemoved, which is already assigned
+        uint256 realTax = FullMath.mulDiv(realRemoved, nominalTax, removedNominal);
         realTaxCharged = realTax;
```

**Why it stops the exploit.** The run still asks for a 1000 single-token removal with `minReceive` 0. `realTax` is now 100, `removedBalance` is 900, and the facet transfers 900. The exploit then reads `chargedTax` as 100, so `require(chargedTax == 0, "fee skipped")` reverts. The removal is rolled back: the facet still holds 1000, the caller receives 0, and earnings stay 0. An honest call of the same function returns 900, leaves 100 in the facet, and credits 100 of earnings.

**Provenance.** Sherlock issue 311 recommended replacing `removedBalance` with `realRemoved` in the `mulDiv`. Burve shipped that substitution in `ValueFacet.removeValueSingle` ([commit ca58c88](https://github.com/itos-finance/Burve/commit/ca58c88be97e8f3f7a4617b171377d77fca52cdc)). The same commit also changes `Closure.removeValueSingle` accounting; this PoC's `Closure` returns a fixed 1000 and 100, so the patch applies only the `ValueFacet` line.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56955-h-6-fee-bypass-in-valuefacetremovevaluesingle-sherlock-burve.sol](patch/src/test/56955-h-6-fee-bypass-in-valuefacetremovevaluesingle-sherlock-burve.sol); [test/56955-h-6-fee-bypass-in-valuefacetremovevaluesingle-sherlock-burve_patch.sol](test/56955-h-6-fee-bypass-in-valuefacetremovevaluesingle-sherlock-burve_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_single_removal_pays_1000_and_records_no_fee` (control, original code) | PASS: charged tax 0, caller received 1000, earnings 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `fee skipped`; facet still holds 1000, caller balance 0 |
| `test_patched_singleRemovalKeepsFee` (functionality) | PASS: honest removal pays 900, earnings 100, facet keeps 100; `minReceive` 901 reverts with `slip` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed facet. "Go to the fix" stops on the store of `realTaxCharged`, where via-IR records the corrected `mulDiv`.

## How to reproduce

```bash
cd 56955-h-6-fee-bypass-in-valuefacetremovevaluesingle-sherlock-burve_exp
forge test -vv
```

`test_single_removal_pays_1000_and_records_no_fee` asserts a 0 fee and a 1000 payout. `test_control_realRemoved_keeps_100_fee` asserts a 900 payout and 100 of earnings. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/56955-h-6-fee-bypass-in-valuefacetremovevaluesingle-sherlock-burve.md
- Sherlock issue 311: https://github.com/sherlock-audit/2025-04-burve-judging/issues/311
- Blamed lines: https://github.com/sherlock-audit/2025-04-burve/blob/main/Burve/src/multi/facets/ValueFacet.sol#L214-L245
- Fix: https://github.com/itos-finance/Burve/commit/ca58c88be97e8f3f7a4617b171377d77fca52cdc
