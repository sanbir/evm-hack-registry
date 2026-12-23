# LEND H-18: incorrect `srcEid` check in `borrowWithInterest` (cross-chain debt reads 0 → liquidation evasion)

> **Vulnerability classes:** cross-chain · wrong-endpoint-id-field · liquidation-evasion · accounting-under-report
>
> **Reproduction:** a faithful minimal reproduction of `LendStorage.borrowWithInterest`
> (Sherlock `2025-05-lend-audit-contest`, commit `713372a1`). The vulnerable function
> is reproduced **verbatim** (marked `@>`); the lToken interest index and the
> liquidation gate are faithful minimal doubles. Local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58387-h-18-incorrect-srceid-check-in-borrowwithinterest-sherlock-l.md -->
<!-- date: 2025-05 -->

## Root cause

`LendStorage.borrowWithInterest` sums a borrower's cross-chain debt on the current
chain. When a cross-chain borrow is stored on the **source** chain (Chain A), the
record's fields are set to `srcEid = ChainB` (the destination) and
`destEid = ChainA` (the current chain). But the filter uses the wrong field:

```solidity
Borrow[] memory borrows = crossChainBorrows[borrower][_token];
...
for (uint256 i = 0; i < borrows.length; i++) {
    if (borrows[i].srcEid == currentEid) {                         // @> wrong field
        borrowedAmount +=
            (borrows[i].principle * LTokenInterface(_lToken).borrowIndex()) / borrows[i].borrowIndex;
    }
}
return borrowedAmount;
```

`borrows[i].srcEid` is `ChainB`, and `currentEid` is `ChainA`, so the condition is
**never true** on the source chain. Every real cross-chain borrow is skipped and
`borrowWithInterest` returns **0**.

## Impact

- **Cross-chain debt is invisible.** An account with a real cross-chain borrow reads
  as having zero cross-chain debt, so `getHypotheticalAccountLiquidity` treats it as
  over-collateralized.
- **Liquidation evasion → bad debt.** An underwater cross-chain borrower cannot be
  liquidated (the liquidation path sees no debt), so the protocol eats the loss. The
  same under-report also lets the borrower draw further borrows against phantom
  capacity.
- In the PoC, a 1,000-token underwater borrow reads as **0**; the liquidation attempt
  no-ops and the borrower retains the full 1,000-token principal.

## Attack walkthrough

```mermaid
flowchart TD
  A["Chain A record: srcEid = ChainB, destEid = ChainA (= currentEid)"] --> B["borrowWithInterest iterates borrows"]
  B --> C{"borrows[i].srcEid == currentEid ?"}
  C -->|"ChainB == ChainA → false"| D["borrow skipped"]
  D --> E["borrowedAmount = 0"]
  E --> F["account looks healthy → liquidation no-ops"]
  F --> G["underwater borrower keeps the 1,000-token principal"]
```

## PoC

Registry (Foundry, local deploy — exploit path + a fixed-filter control):

```bash
cd 58387-h-18-incorrect-srceid-check-in-borrowwithinterest-sherlock_exp
forge test -vv
```

Expected: `test_attacker_evadesLiquidation` PASS (reported debt **0** vs a real
`1_000e18` borrow; principal retained) and `test_control_fixedReportsDebtAndLiquidates`
PASS (fixed `destEid == currentEid` filter reports the real `1_000e18`). The browser
EVM Playground is served at
`/hacks/58387-h-18-incorrect-srceid-check-in-borrowwithinterest-sherlock/`.

## Remediation

Filter cross-chain borrows on the source chain by `destEid == currentEid`, matching
how the records are actually stored:

```diff
-    if (borrows[i].srcEid == currentEid) {
+    if (borrows[i].destEid == currentEid) {
```

## Fix

**Filter the source chain's cross-chain borrows by destEid, not srcEid.** One condition in
`LendStorage.borrowWithInterest()` changes: a `crossChainBorrows` record counts when
`destEid == currentEid`, which is how the source chain stores it. The collaterals branch,
the storage layout and the external interface are unchanged. The patched copy of the PoC
also changes one harness line (below) and rewords the comments that described the bug, so
the patched source reads as patched; neither is part of the fix.

```diff
             for (uint256 i = 0; i < borrows.length; i++) {
-                // @> WRONG FIELD: records store destEid == currentEid on the source
-                // @> chain, so `srcEid == currentEid` is never true and the borrow
-                // @> is skipped — borrowWithInterest returns 0 for real debt.
-                if (borrows[i].srcEid == currentEid) {
+                // FIX: on the source chain a borrow record is stored with
+                // destEid == currentEid (srcEid is the other chain), so filter on
+                // destEid — every real cross-chain borrow is now counted.
+                if (borrows[i].destEid == currentEid) {
                     borrowedAmount +=
                         (borrows[i].principle * LTokenInterface(_lToken).borrowIndex()) / borrows[i].borrowIndex;
                 }
```

**Why it stops the exploit.** The attack relies on the liquidator reading 0 debt for a borrow
recorded as `srcEid = ChainB, destEid = ChainA`. With the fix the record matches on `destEid`,
`borrowWithInterest()` returns the real 1,000e18, and `tryLiquidate()` seizes the full
1,000e18 from the borrower, who keeps 0. The run still completes, and the kept-funds sink
(the measured profit) ends with 0 instead of 1,000e18.

The original PoC passes the kept-funds sink as the liquidation's seize address too, so the
sink would read 1,000e18 in both versions. In the patched copy, the `Exploit` seizes to the
`Liquidator` instead, so the sink counts only what the borrower kept:

```diff
-        // Liquidation attempt: reads 0 debt (bug) → no seizure.
-        liquidator.tryLiquidate(address(this), address(lToken), SINK);
+        // Liquidation attempt: seized debt goes to the liquidator, not the kept-funds sink.
+        liquidator.tryLiquidate(address(this), address(lToken), address(liquidator));
```

**Provenance.** The main Sherlock issue (#831) has no mitigation. Its duplicate
[#299](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/299)
recommends exactly this one-field change, and the patch follows it. Sherlock records that the
LEND team fixed the issue in commit `8df0853` of `tenfinance/Lend-V2`, but that repository is
not public, so the shipped diff could not be checked.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58387-h-18-incorrect-srceid-check-in-borrowwithinterest-sherlock.sol](patch/src/test/58387-h-18-incorrect-srceid-check-in-borrowwithinterest-sherlock.sol);
[test/58387-h-18-incorrect-srceid-check-in-borrowwithinterest-sherlock_patch.sol](test/58387-h-18-incorrect-srceid-check-in-borrowwithinterest-sherlock_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attacker_evadesLiquidation` (control, original code) | PASS: reported debt 0 against a real 1,000e18 borrow; liquidation skipped, principal kept |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reported debt 1,000e18; the liquidator's `transferFrom(borrower, liquidator, 1,000e18)` fires; borrower keeps 0, kept-funds sink 0 |
| `test_patched_liquidatesUnderwaterBorrowerWithInterest` (functionality) | PASS: index 1.1 → debt 1,100e18, liquidation seizes 1,100e18 |
| `test_patched_otherChainRecordsAndHealthyAccountsUnaffected` (functionality) | PASS: a record with `destEid = ChainB` is still excluded (debt 250e18 of 1,250e18 recorded); an account with no debt reads 0 and is not liquidated |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `LendStorage`. "Go to the fix" stops on the `destEid` check, which
now matches, and the next step adds the 1,000-token borrow to the debt.

## References

- Sherlock 2025-05-lend-audit-contest, issue #831: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/831
- Vulnerable code: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/713372a1ccd8090ead836ca6b1acf92e97de4679/Lend-V2/src/LayerZero/LendStorage.sol#L478-L503
