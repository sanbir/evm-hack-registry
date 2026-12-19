# FairSide — missing abs in arctan overpays 89200000000000000 FSD

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/arithmetic/precision-loss

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42204-h-08-incorrect-implementation-of-arctan-in-the-contract-fair.md -->
<!-- date: 2021-05 -->

## Key info

| | |
|---|---|
| **Protocol** | FairSide |
| **Finding** | Code4rena H-08, AuditVault 42204 |
| **Vulnerable code** | `FairSideFormula._arctan` |
| **Harm** | At capital 1e18 the curve mints **551361581698724154** FSD. The paper's abs formula mints **462161581698724154**. The buyer is overpaid by **89200000000000000** FSD |
| **Chain** | local synthetic |

## TL;DR

`_arctan` implements `a * pi/4 - a * (a - 1) * (APPROX_A + APPROX_B * a)`. The paper, and the fix in the report, uses `abs(a)` in both `(a - 1)` and `APPROX_B * a`. `arcs` calls `arctan` with `a = 1 - arcInner`. When the capital pool makes `arcInner` larger than 1, `a` is negative and the two formulas diverge. For the reduced constants here, capital 1e18 gives `a = -0.5e18`. The buggy curve mints 551361581698724154 FSD. The corrected curve mints 462161581698724154 FSD.

## The vulnerable code

The report's corrected function is:

```solidity
function _arctan(int256 a) internal pure returns (int256) {
    int256 aa = a < 0 ? -a : a;
    return mul(a, PI_4) - mul(mul(a, aa - ONE), APPROX_A + mul(APPROX_B, aa));
}
```

The contract omits both `abs` calls:

```solidity
function _arctan(int256 a) internal pure returns (int256) {
    int256 linear = mul(a, PI_4);
    // @> VULN: (a - ONE) and APPROX_B * a use raw a; the paper uses abs(a), and this a is negative
    int256 wrong = mul(mul(a, a - ONE), APPROX_A + mul(APPROX_B, a));
    return linear - wrong;
}
```

`PI_4` is 785398163397448309, `APPROX_A` is 0.2447e18, `APPROX_B` is 0.0663e18. The original contract uses ABDKMathQuad; this reduction keeps the same algebra in 1e18 fixed point, which is what the report's expression evaluates to. On a positive `a` the two forms match. The bug is only the negative branch.

`arcs` builds `a` as `ONE - arcInner` with `arcInner = MULTIPLIER * x / fS3_4`. Here `MULTIPLIER` is 3e18 and `fS3_4` is 2e18, so capital `x = 1e18` gives `arcInner = 1.5e18` and `a = -0.5e18`.

## Root cause

The approximation is even in the quadratic part and odd in the leading `a * pi/4`. Taking `abs` only on the quadratic factor keeps the sign on the linear term and the shape on the correction. Using the signed `a` inside `(a - 1)` and `APPROX_B * a` changes the correction whenever `a` is negative, so `calculateDeltaOfFSD` mints or burns the wrong number of FSD.

## Preconditions

The buyer calls `buy` with capital 1e18. No role is required. The pool parameters above are the ones that push `arcInner` past 1. A smaller capital that keeps `a` positive does not show the gap.

## Attack walkthrough

1. `buy(1e18)` sets `arcInner = 3e18 * 1e18 / 2e18 = 1.5e18` and `a = -0.5e18`.
2. `_arctan` evaluates the form without `abs`. The signed result is -551361581698724154.
3. The curve mints the absolute value, 551361581698724154 FSD, to the buyer.
4. The corrected form, `a * pi/4 - a * (abs(a) - 1) * (APPROX_A + APPROX_B * abs(a))`, returns -462161581698724154. The fair payout is 462161581698724154 FSD.
5. The difference is 89200000000000000 FSD. That is the extra amount minted.

The control contract uses the report's `abs` form. `buy(1e18)` mints 462161581698724154 FSD and nothing more. For capital 0.5e18, where `a` stays positive, the buggy quote and the fair quote are equal.

## Diagrams

```mermaid
flowchart TD
    A["Capital 1e18 makes arcInner 1.5e18"] --> B["a equals negative one half"]
    B --> C["arctan uses raw a instead of abs a"]
    C --> D["Curve mints 551361581698724154 FSD"]
    D --> E["Paper formula pays 462161581698724154 FSD"]
    E --> F["Buyer is overpaid by 89200000000000000 FSD"]
```

## Impact

The buyer receives 551361581698724154 FSD for a curve input whose fair payout is 462161581698724154 FSD. The protocol mints 89200000000000000 extra FSD. The same wrong delta is what `calculateDeltaOfFSD` would burn on the way down, so a negative capital move burns the wrong amount as well. The control mints exactly 462161581698724154, which is the report's corrected expression at this input.

## Remediation

Use the expression from the report: `a * abs(a)` is not required, but both `(a - ONE)` and `APPROX_B * a` must use `abs(a)`. Leave the leading `a * pi/4` signed. That is the change FairSide shipped in PR 4.

## Fix

**Use abs(a) in both correction terms of _arctan.** `_arctan` now takes `abs(a)` in `(a - ONE)` and in `APPROX_B * a`. The leading `a * PI_4` stays signed. Storage layout and the external interface are unchanged. This is the expression Code4rena H-08 recommends ([report](https://code4rena.com/reports/2021-05-fairside)).

```diff
     function _arctan(int256 a) internal pure returns (int256) {
         int256 linear = mul(a, PI_4);
-        // @> VULN: (a - ONE) and APPROX_B * a use raw a; the paper uses abs(a), and this a is negative
-        int256 wrong = mul(mul(a, a - ONE), APPROX_A + mul(APPROX_B, a));
-        return linear - wrong;
+        int256 aa = a < 0 ? -a : a; // FIX: paper and report use abs(a) in both slots
+        int256 corr = mul(mul(a, aa - ONE), APPROX_A + mul(APPROX_B, aa));
+        return linear - corr;
     }
```

**Why it stops the exploit.** At capital 1e18, `a` is -0.5e18. The patched `_arctan` returns -462161581698724154, so `buy` mints 462161581698724154 FSD. The run then requires `paid == 551361581698724154` and reverts with `paid`. The mint is rolled back: the buyer holds 0 FSD and `totalSupply` is 0. An honest `buy(1e18)` on the patched curve pays 462161581698724154.

**Provenance.** Code4rena H-08 recommends the abs form of `_arctan` ([finding #73](https://github.com/code-423n4/2021-05-fairside-findings/issues/73)). FairSide confirmed the issue and wrote "Fixed in PR#4". The contest repository and that pull request now return 404, so the shipped diff cannot be inspected. The patch applies the report's recommended expression in this PoC's 1e18 `mul` helper. `_arctanFair` already used that form and is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/42204-h-08-incorrect-implementation-of-arctan-in-the-contract-fair.sol](patch/src/test/42204-h-08-incorrect-implementation-of-arctan-in-the-contract-fair.sol); [test/42204-h-08-incorrect-implementation-of-arctan-in-the-contract-fair_patch.sol](test/42204-h-08-incorrect-implementation-of-arctan-in-the-contract-fair_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_overpays_89200000000000000` (control, original code) | PASS: paid 551361581698724154, fair 462161581698724154, overpay 89200000000000000 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `paid`; buyer holds 0 FSD; a later `buy(1e18)` pays 462161581698724154 |
| `test_patched_buyPaysFairOnNegativeAndPositiveA` (functionality) | PASS: capital 1e18 pays 462161581698724154; capital 0.5e18 still matches `fairDelta` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed curve. "Go to the fix" stops on the correction that now uses `abs(a)`.

## How to reproduce

```bash
cd 42204-h-08-incorrect-implementation-of-arctan-in-the-contract-fair_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/42204-h-08-incorrect-implementation-of-arctan-in-the-contract-fair.md
- Code4rena report: https://code4rena.com/reports/2021-05-fairside
- Finding: https://github.com/code-423n4/2021-05-fairside-findings/issues/73
- Contest source: https://github.com/code-423n4/2021-05-fairside (`FairSideFormula.sol` `_arctan`, May 2021)
- Fix: https://github.com/fairside-core/2021-05-fairside/pull/4
