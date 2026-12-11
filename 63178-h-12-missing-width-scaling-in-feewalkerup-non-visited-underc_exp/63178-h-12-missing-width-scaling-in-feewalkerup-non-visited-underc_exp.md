# Ammplify: A compounding maker on a width-8 non-visited node is credited only 1/8 (1 ether) of the 8 

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63178-h-12-missing-width-scaling-in-feewalkerup-non-visited-underc.md -->

## Root cause

A compounding maker on a width-8 non-visited node is credited only 1/8 (1 ether) of the 8 ether of fees it earned; the ~87.5% shortfall (7 ether) is stranded and permanently unclaimable, recorded as LOST-FEE to the SINK.

```solidity
        node.fees.makerXFeesPerLiqX128 += colMakerXRateX128;
        node.fees.makerYFeesPerLiqX128 += colMakerYRateX128;
        // We round down to avoid overpaying dust.
        uint256 compoundingLiq = node.liq.mLiq - node.liq.ncLiq; // @> missing `* key.width()`: compounding maker fees undercredited by a factor of width on non-visited nodes
        node.fees.xCFees = add128Fees(
            node.fees.xCFees,
```

## Why it's exploitable here

A compounding maker on a width-8 non-visited node is credited only 1/8 (1 ether) of the 8 ether of fees it earned; the ~87.5% shortfall (7 ether) is stranded and permanently unclaimable, recorded as LOST-FEE to the SINK.

## Attack path

```mermaid
flowchart TD
  S0["Liquidity struct declared"]
  S1["Non-compounding liquidity field"]
  S2["Taker fee-rate parameter"]
  S3["Accrue maker per-liq fee rate"]
  S4["Compounding liq missing width scaling"]
  H["A compounding maker on a width-8 non-visited node is credited only 1/8"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L41** — Liquidity struct declared: Setup: the `Liq` struct holds a node's compounding and non-compounding liquidity figures.
2. **L43** — Non-compounding liquidity field: Setup: `ncLiq` is the node's non-compounding liquidity, subtracted to isolate compounding liq.
3. **L87** — Taker fee-rate parameter: Setup: incoming `colTakerYRateX128` fee-rate input for the walk-up accrual.
4. **L97** — Accrue maker per-liq fee rate: Adds `colMakerXRateX128` into the node's per-liquidity maker fee accumulator.
5. **L100** — Compounding liq missing width scaling: Root cause: `compoundingLiq` is raw `mLiq - ncLiq` with no node-width multiplier, so a width-8 node credits only 1/8 of earned fees.
6. **L107** — Fold under-scaled fees in: Adds the under-scaled compounding fees into `yCFees`, locking in the ~87.5% shortfall the maker can never claim.
7. **L123** — Fee-summation helper: Setup: `add128Fees` sums the base and addend fee amounts — here summing the already-undercredited value.

## Fix

**Multiply the compounding liquidity by the node width on the non-visited path.** In
`FeeWalker.up`, the non-visited (propagation) path now computes
`compoundingLiq = (mLiq - ncLiq) * width`, the same formula the visited path uses. That is the
only code change; two comments that called `width` unused are updated. The storage layout and
the interface are unchanged. This is the fix Ammplify shipped
([commit 0aa5fe3](https://github.com/itos-finance/AmmplifyPublic/commit/0aa5fe3981237197e8ee602ccee46a0eb91933b9),
`uint256(node.liq.mLiq - node.liq.ncLiq) * key.width()`); in the PoC `width` stands for `key.width()`.

```diff
     /// @notice Faithful embedding of the non-visited (propagation) crediting path.
-    ///         `width` is available (as key.width() is in the real code) but the
-    ///         non-visited path never applies it — that is the bug.
+    ///         `width` stands for key.width() in the real code; the patched path
+    ///         multiplies the compounding quantity by it, as the visited path does.
     function up(
 ...
     ) public pure returns (Node memory) {
-        width; // available via key.width() in the real code; unused on this path (the defect)
+        // `width` is key.width() in the real code; applied to compoundingLiq below (the fix)
         // ─── VERBATIM non-visited crediting block (Ammplify Fee.sol L249-L267) ───
 ...
         // We round down to avoid overpaying dust.
-        uint256 compoundingLiq = node.liq.mLiq - node.liq.ncLiq; // @> missing `* key.width()`: compounding maker fees undercredited by a factor of width on non-visited nodes
+        uint256 compoundingLiq = uint256(node.liq.mLiq - node.liq.ncLiq) * width; // FIX: width-scaled like the visited path (rates are per column-liquidity)
         node.fees.xCFees = add128Fees(
```

**Why it stops the exploit.** The maker rate passed to `up` is per unit of column-liquidity
(its denominator includes the width), so the compounding quantity it multiplies must be
width-scaled too. For the PoC's width-8 node (`mLiq` 1200, `ncLiq` 200, rate 0.001) the patched
walker credits `(1200 - 200) * 8 * 0.001 = 8` ether to `xCFees` and `yCFees`, the full fee
earned, instead of 1 ether. The run's check that the credit is 1/width of the earned fee
(`require(buggyXCFees == correctXCFees / WIDTH)`) reverts with `not 1/width under-credit`, the
run is rolled back, nothing is stranded in the fee pool and the sink holds 0 LOST-FEE.

**Provenance.** The Sherlock finding (issue #465) recommends multiplying by `key.width()` on the
non-visited path; Ammplify's commit 0aa5fe3 made exactly that one-line change, which this patch
applies. A later Ammplify commit (22aec3b, "Use un-widthed liquidity when working with rates")
reworked the rate units across the fee walker, so the current code uses the unscaled quantity on
both paths with per-liquidity rates; that redesign is not part of this minimal patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63178-h-12-missing-width-scaling-in-feewalkerup-non-visited-underc.sol](patch/src/test/63178-h-12-missing-width-scaling-in-feewalkerup-non-visited-underc.sol);
[test/63178-h-12-missing-width-scaling-in-feewalkerup-non-visited-underc_patch.sol](test/63178-h-12-missing-width-scaling-in-feewalkerup-non-visited-underc_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_nonVisitedPath_undercreditsCompoundingMakerByWidth` (control, original code) | PASS: maker credited 1 ether of the 8 earned; 7 ether stranded, 7 LOST-FEE marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `not 1/width under-credit`; 0 LOST-FEE, nothing stranded; the patched walker credits 8 ether, equal to the width-scaled reference |
| `test_patched_feeAccrualScalesWithWidth` (functionality) | PASS: per-liquidity accumulators unchanged; credit 1, 2, 8, 64 ether at width 1, 2, 8, 64; 0 with no compounding liquidity; two walks add up to 16 ether |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed walker. "Go to the fix" stops on the `compoundingLiq` line that now
multiplies by the width.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63178-h-12-missing-width-scaling-in-feewalkerup-non-visited-underc_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A compounding maker on a width-8 non-visited node is credited only 1/8 (1 ether) of the 8 ether of fees it earned; the ~87.5% shortfall (7 e**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
