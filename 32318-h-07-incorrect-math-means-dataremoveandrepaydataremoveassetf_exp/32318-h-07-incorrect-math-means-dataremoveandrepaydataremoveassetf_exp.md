# Tapioca DAO — Incorrect math means removeAssetFromSGL will never work once SGL has accrued interest

> **Vulnerability classes:** vuln/logic/argument-type-confusion · vuln/availability/liveness-brick · vuln/accounting/rebase-scaling

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/32318-h-07-incorrect-math-means-dataremoveandrepaydataremoveassetf.sol](test/32318-h-07-incorrect-math-means-dataremoveandrepaydataremoveassetf.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/32318-h-07-incorrect-math-means-dataremoveandrepaydataremoveassetf.md -->
<!-- date: 2024-02 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — an ordinary, well-covered withdrawal through the Magnetar periphery helper permanently reverts the instant the Singularity market has accrued any interest at all |
| **Protocol** | [Tapioca DAO](https://tapioca.xyz) — an omnichain money market; `Singularity` is its lending market, `YieldBox` its shared token-share vault, `Magnetar` a periphery helper that batches user actions |
| **Vulnerable code** | `MagnetarOptionModule.removeAssetFromSGL` — converts a withdrawal AMOUNT into raw YieldBox shares via `toShare`, then passes those shares into `Singularity.removeAsset()`'s `fraction` parameter, which `SGLCommon._removeAsset` scales by the pool's ENTIRE value (idle + lent out) |
| **Bug class** | Argument-type confusion: raw YieldBox shares passed where a `totalAsset.base`-denominated fraction is expected |
| **Finding** | Code4rena — Tapioca, 2024-02 · #32318 · reporter **KIntern_NA** |
| **Report** | [code4rena.com/reports/2024-02-tapioca](https://code4rena.com/reports/2024-02-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/32318-h-07-incorrect-math-means-dataremoveandrepaydataremoveassetf.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain). Tapioca confirmed the bug and shipped a fix PR. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC
keeps the three blamed lines verbatim — the `toShare` conversion and the
`removeAsset` call in `MagnetarOptionModule`, and the fraction-scaling formula
in `SGLCommon._removeAsset` — so the "will never work" outcome becomes a
measurable, asserted revert.

---

## TL;DR

1. A user asks the Magnetar periphery helper to withdraw a specific **amount**
   of the underlying asset from a Singularity market via
   `removeAssetFromSGL`.
2. Magnetar converts that amount into raw **YieldBox shares** with
   `yieldBox.toShare(assetId, removeAmount, false)`.
3. It then passes those raw shares straight into
   `Singularity.removeAsset(user, to, share)`'s third parameter — which
   Singularity's `_removeAsset` treats as a **fraction of `totalAsset.base`**
   (its own internal LP-accounting unit), not as YieldBox shares.
4. `_removeAsset` scales that "fraction" by `allShare = totalAsset.elastic +
   yieldBox.toShare(totalBorrow.elastic)` — the pool's **entire** value,
   including everything currently lent out to borrowers.
5. The two quantities only coincide while `totalAsset.elastic ==
   totalAsset.base`, i.e. **before any interest-bearing borrow exists**. The
   instant the market has any outstanding borrow interest, the resulting
   `share` figure exceeds the pool's real idle balance and the subtraction
   underflows — reverting the entire withdrawal.
6. **Every withdrawal through this path permanently fails once the market has
   accrued any interest at all** — exactly the report's title.

---

## The vulnerable code

The Magnetar conversion and mis-plumbed call (verbatim,
`MagnetarOptionModule.sol`):

```solidity
uint256 share = yieldBox_.toShare(_assetId, _removeAmount, false); // L153

singularity_.removeAsset(data.user, removeAssetTo, share);          // L158-159
```

Singularity's fraction-scaling formula, which the caller above never
satisfies once interest has accrued (verbatim, `SGLCommon.sol` L199-216):

```solidity
function _removeAsset(address from, address to, uint256 fraction) internal returns (uint256 share) {
    if (totalAsset.base == 0) {
        return 0;
    }
    Rebase memory _totalAsset = totalAsset;
    uint256 allShare = _totalAsset.elastic + yieldBox.toShare(assetId, totalBorrow.elastic, false);
    share = (fraction * allShare) / _totalAsset.base; // @> fraction must be base-denominated, NOT raw shares
}
```

## Root cause

`fraction` is Singularity's own internal accounting unit — a share of the
pool's *total* claim (idle liquidity plus everything currently out on loan),
scaled against `totalAsset.base` (the LP-fraction supply). Raw YieldBox
shares of a withdrawal amount are a completely different unit that happens to
numerically coincide with a base-denominated fraction only in the special
case where the pool has never had any borrow activity. Magnetar's helper
computes the wrong unit and hands it directly to a function whose scaling
factor grows monotonically with every unit of interest the market accrues.

## Preconditions

- The Singularity market has any outstanding borrow (`totalBorrow.elastic >
  0`) — i.e. it has accrued **any** interest at all, which is the normal
  steady state of a functioning lending market.
- A user calls `removeAssetFromSGL` for any amount that, once mis-scaled by
  `allShare / totalAsset.base`, exceeds the pool's actual idle YieldBox
  balance.

## Attack walkthrough

From [output.txt](output.txt):

1. A depositor puts 2000 units into the Singularity market via `addAsset`
   (`totalAsset.elastic == totalAsset.base == 2000`).
2. The market accrues interest from normal borrowing activity
   (`totalBorrow.elastic` grows to 3000).
3. The depositor asks Magnetar to withdraw 1000 units — only half of their
   own stake, comfortably covered by both their SGL balance and the market's
   real liquidity.
4. Magnetar computes `share = toShare(1000) = 1000` and passes it as
   `fraction` into `removeAsset`. Singularity computes `allShare = 2000 +
   3000 = 5000` and `share = 1000 * 5000 / 2000 = 2500` — **2.5x more than the
   pool's actual idle balance (2000)**.
5. `totalAsset.elastic -= 2500` underflows against the actual idle balance of
   2000 and **reverts**. **HARM:** the withdrawal fails completely, even
   though the request was entirely reasonable and well within the user's
   means.
6. A control call directly against Singularity, using the correctly-scaled
   fraction the report's suggested fix (`getFractionForAmount`) would
   produce, succeeds and returns exactly the requested amount — proving the
   market itself is solvent and functional. The bug is purely Magnetar's
   argument-type confusion.

## Diagrams

```mermaid
flowchart TD
    A["User deposits 2000 into Singularity"] --> B["Market accrues interest -- totalBorrow.elastic = 3000"]
    B --> C["User asks Magnetar to withdraw 1000 -- half their own stake"]
    C --> D["Magnetar: share = toShare(1000) = 1000"]
    D --> E["VULN: removeAsset(user, to, 1000) -- 1000 treated as a BASE-denominated fraction"]
    E --> F["allShare = elastic(2000) + toShare(borrowElastic=3000) = 5000"]
    F --> G["share = fraction * allShare / base = 1000 * 5000 / 2000 = 2500"]
    G --> H{"2500 <= idle balance (2000)?"}
    H -- no --> I["totalAsset.elastic -= 2500 UNDERFLOWS -- REVERT"]
    I --> J["Harm: withdrawal permanently fails"]
```

```mermaid
sequenceDiagram
    participant U as User (well-covered, reasonable request)
    participant M as MagnetarOptionModule
    participant S as Singularity

    U->>M: removeAssetFromSGL(amount = 1000)
    M->>M: share = yieldBox.toShare(1000) = 1000
    M->>S: removeAsset(user, to, 1000)  #59 VULN: raw shares passed as fraction
    S->>S: allShare = elastic + toShare(borrowElastic) = 5000
    S->>S: share = fraction * allShare / base = 2500
    S--xM: revert (underflow: idle balance 2000 < 2500)
    M--xU: revert -- withdrawal permanently fails
```

## Impact

- Any withdrawal through `removeAssetFromSGL` reverts once the market has
  accrued any interest at all — which is the normal, expected state of a
  functioning lending market, not an edge case.
- This is a **liveness brick** on a core user action (withdrawing deposited
  assets), not a fund-extraction bug: users cannot get their own money out
  through this path at all, for as long as the market has any outstanding
  interest.
- Because the mis-scaling amplifies with the size of outstanding borrow
  relative to idle liquidity, the failure gets *more* certain, not less, the
  longer the market operates normally — the bug does not self-resolve.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/32318-h-07-incorrect-math-means-dataremoveandrepaydataremoveassetf.md
- Original report: https://code4rena.com/reports/2024-02-tapioca
- Reduced-source provenance: blamed lines quoted directly from the AuditVault
  finding, which cites
  `github.com/Tapioca-DAO/tapioca-periph` commit
  `2ddbcb1cde03b548e13421b2dba66435d2ac8eb5`,
  `contracts/Magnetar/modules/MagnetarOptionModule.sol` (L153, L158-159), and
  `github.com/Tapioca-DAO/Tapioca-bar` commit
  `c2031ac2e2667ac8f9ac48eaedae3dd52abef559`,
  `contracts/markets/singularity/SGLCommon.sol` (L199-216).

## Taxonomy (AuditVault)

- **genome:** precision-loss, specific-token-type, direct-drain, integer-bounds
- **sector:** governance, lending, token
- **severity:** high

## Fix

**Convert the withdrawal amount into a Singularity fraction before calling removeAsset.**
`removeAssetFromSGL` now turns the requested amount into a `totalAsset.base`-denominated fraction
with a private `_getFractionForAmount` helper and passes that fraction to `removeAsset`, instead of
raw YieldBox shares. Nothing else changes: Singularity, the storage layout and the
`removeAssetFromSGL` signature are as before. This is the fix Tapioca shipped
([tapioca-periph commit a22fdf0](https://github.com/tredesboi/tapioca-periph/commit/a22fdf0efe5a63538e072f4947ed65fd72e029a2),
linked from [issue #159](https://github.com/code-423n4/2024-02-tapioca-findings/issues/159)).

```diff
     ) external returns (uint256 share) {
-        // @> VULN (MagnetarOptionModule.sol L153): computes the (incorrectly
-        // rounded down) amount of YieldBox shares corresponding to the
-        // withdrawal AMOUNT the user asked for.
-        share = yieldBox_.toShare(assetId_, removeAmount, false);
+        // FIX (tapioca-periph a22fdf0): convert the withdrawal AMOUNT into a
+        // totalAsset.base-denominated fraction, using the same pool value
+        // (idle + lent out) that Singularity prices its fractions with.
+        uint256 fraction = _getFractionForAmount(singularity_, removeAmount);
 
-        // @> VULN (MagnetarOptionModule.sol L158-159): passes those raw
-        // YieldBox shares straight into `removeAsset`'s `fraction` parameter
-        // -- Singularity interprets this as a fraction of totalAsset.base,
-        // NOT as YieldBox shares. The two only agree while
-        // totalAsset.elastic == totalAsset.base (no interest accrued yet).
-        share = singularity_.removeAsset(user, removeAssetTo, share);
+        // FIX (tapioca-periph a22fdf0): pass that fraction -- the unit
+        // `removeAsset` expects -- instead of raw YieldBox shares.
+        // Singularity scales it back by allShare / totalAsset.base, so the
+        // user gets the shares of the amount they asked for, whether or not
+        // interest has accrued.
+        share = singularity_.removeAsset(user, removeAssetTo, fraction);
     }
+
+    /// @dev same method from MagnetarHelper (getFractionForAmount),
+    ///      copied here as in tapioca-periph commit a22fdf0.
+    function _getFractionForAmount(Singularity singularity, uint256 amount) private view returns (uint256 fraction) {
+        (uint256 totalAssetShare, uint256 totalAssetBase) = singularity.totalAsset();
+        (uint256 totalBorrowElastic, ) = singularity.totalBorrow();
+        uint256 assetId = singularity.assetId();
+
+        MockYieldBox yieldBox = singularity.yieldBox();
+
+        uint256 share = yieldBox.toShare(assetId, amount, false);
+        uint256 allShare = totalAssetShare + yieldBox.toShare(assetId, totalBorrowElastic, true);
+
+        fraction = allShare == 0 ? share : (share * totalAssetBase) / allShare;
+    }
```

**Why it stops the exploit.** The withdrawal broke because 1000 raw shares were read as a fraction
and scaled by `allShare / totalAsset.base` = 5000 / 2000, asking the pool for 2500 shares when it
held 2000 idle. With the fix, 1000 is first priced against the same pool value:
fraction = 1000 × 2000 / 5000 = 400. Singularity scales that back to 400 × 5000 / 2000 = 1000
shares, so the user gets exactly what they asked for and the idle balance goes from 2000 to 1000
with no underflow. In the PoC's run the Magnetar call now succeeds, so its harm check
`require(!ok, ...)` reverts and the run is rolled back.

**Provenance.** The audit's mitigation pointed at the unused `getFractionForAmount` helper;
Tapioca's commit a22fdf0 (PR #208) copies that helper into `MagnetarOptionModule` as
`_getFractionForAmount`, passes its result to `removeAsset` and keeps the returned share. The
Tapioca-DAO repository is no longer public, so the commit was read from a public mirror. The patch
applies the commit as written, with the reduced PoC's types (`uint256` rebase fields,
`MockYieldBox`). The now-unused `yieldBox_` and `assetId_` parameters stay so the function's
interface does not change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/32318-h-07-incorrect-math-means-dataremoveandrepaydataremoveassetf.sol](patch/src/test/32318-h-07-incorrect-math-means-dataremoveandrepaydataremoveassetf.sol);
[test/32318-h-07-incorrect-math-means-dataremoveandrepaydataremoveassetf_patch.sol](test/32318-h-07-incorrect-math-means-dataremoveandrepaydataremoveassetf_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_removeAssetFromSGL_revertsOnceInterestHasAccrued` (control, original code) | PASS: the Magnetar withdrawal of 1000 reverts with 3000 of interest accrued |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with the PoC's harm check; the same withdrawal through Magnetar then pays 1000 shares, burns 400 of fraction, idle 2000 → 1000 |
| `test_patched_withdrawalsPayRequestedAmount` (functionality) | PASS: 200 with no interest (200 fraction burned), 400 after interest (200 fraction burned), then the whole idle balance with no underflow |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Magnetar. "Go to the fix" stops on the line that converts the 1000
requested into a fraction of 400.
