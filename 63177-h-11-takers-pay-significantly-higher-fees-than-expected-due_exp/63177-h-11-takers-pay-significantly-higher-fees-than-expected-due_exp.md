# Ammplify — H-11: Segment-split geometric-mean borrow overstates taker fees

> **Vulnerability classes:** fee-calculation · wrong-state

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`**.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63177-h-11-takers-pay-significantly-higher-fees-than-expected-due.md -->
<!-- date: 2025-09 -->

**AuditVault taxonomy:** `severity/high` · `sector/dex` · `platform/sherlock` · `fee-calculation` · `wrong-state`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — takers overpay fees (segment sum ≫ full-range borrow) |
| **Protocol** | Ammplify |
| **Vulnerable code** | `computeBorrows` uses per-segment geometric mean; tree split inflates sum |
| **Finding** | #63177 / issue 452 · panprog |
| **Compiler** | `^0.8.24` |

---

## TL;DR

1. Full-range borrow at one GM tick is the economically intended base.
2. Segment tree stores liq in multiple nodes; each uses its own GM.
3. Sum of segment borrows ≫ full-range borrow (convexity of amounts vs tick).
4. Fee = rate × inflated base → takers overcharged.

---

## The vulnerable code

```solidity
int24 gmTick = lowTick + (highTick - lowTick) / 2; // @> VULN: per-segment GM
// FIX: compute full-range borrows once, split by width
```

## Diagrams

```mermaid
flowchart TD
    A["Taker range spanning many nodes"] --> B["Each node computeBorrows at own GM"]
    B --> C["Sum segment borrows"]
    D["Full-range GM borrow"] --> E["Expected base"]
    C --> F["Inflated base"]
    E --> G["Fee expected"]
    F --> H["Fee charged much higher"]
```

## Fix

**Borrow the token amounts of the whole segment interval instead of pricing it at its geometric-mean tick.**
`computeBorrows` no longer computes `gmTick`. Each segment borrows the token0 and token1 amounts
between its own two end ticks (the toy equivalents of `getAmount0Delta(low, high)` and
`getAmount1Delta(low, high)`). Only this function changes; `BorrowLedger`, its storage and the
`Exploit` are byte-for-byte the PoC's. This is the change Ammplify shipped in `Data.computeBorrows`
([commit a268edf](https://github.com/itos-finance/AmmplifyPublic/commit/a268edf88de00e28721c9f8686b5472e6c6373f8)).

```diff
         returns (uint256 borrowX, uint256 borrowY)
     {
-        // The tick of the geometric mean.
-        int24 gmTick = lowTick + (highTick - lowTick) / 2; // @> VULN: per-segment GM — sum of segment borrows ≫ full-range borrow when range is tree-split
-        // FIX: compute once on full original range, then split amounts by width
-        return amountsAtTick(gmTick, liq);
+        // FIX: no geometric-mean tick. Borrow the token amounts of the whole [lowTick, highTick] interval
+        (uint256 xLow, uint256 yLow) = amountsAtTick(lowTick, liq); // L/sqrtP and L*sqrtP at the low end
+        (uint256 xHigh, uint256 yHigh) = amountsAtTick(highTick, liq); // ... and at the high end
+        return (xLow - xHigh, yHigh - yLow); // amount0Delta / amount1Delta: segments add up to the full range
     }
```

**Why it stops the exploit.** The overcharge came from pricing every tree segment at its own
midpoint: the amounts are convex in the tick, so the segments' borrows summed to far more than the
range's. Interval deltas telescope instead: for the split at tick 61440,
`(xAt(-122880) - xAt(61440)) + (xAt(61440) - xAt(245760)) = xAt(-122880) - xAt(245760)`, exactly,
also in integer arithmetic. In the PoC's run the vulnerable code books 0.942e18 X + 1.061e18 Y for
the whole range but 1.898e18 X + 2.124e18 Y for the two segments (2.0x, a 10% X fee of 0.190e18
instead of 0.094e18). With the fix both ledgers book 0.320e18 X + 0.355e18 Y and both fees are
0.0320e18 X + 0.0355e18 Y, so `run()` reverts with `split inflates total borrow notionals`.

**Provenance.** The finding's suggested mitigation was to compute the borrow for the taker's full
range and split it across nodes by width. Ammplify instead removed `gmTick` from
`Data.computeBorrows`: `xBorrows = getAmount0Delta(low, high)` and
`yBorrows = getAmount1Delta(low, high)` over the node's interval, replacing
`getAmount0Delta(gm, high)` / `getAmount1Delta(low, gm)`. That makes each node's borrow additive
without having to remember the original range. Note that the corrected base is the range's token
amounts, not the midpoint-priced amounts the write-up above calls "expected". The commit is titled
"Adding twap interval to fee config"; a later commit
([69d545a](https://github.com/itos-finance/AmmplifyPublic/commit/69d545a5bc9c0cdae25e4299b3b765b7195abaa2))
also made borrows one-sided (`takeAsX`), which this bug does not need and the patch leaves out.
In the PoC's toy math `amountsAtTick(t, L)` returns `(L/sqrtP(t), L*sqrtP(t))`, so the interval
deltas are taken between its values at the two ends.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63177-h-11-takers-pay-significantly-higher-fees-than-expected-due.sol](patch/src/test/63177-h-11-takers-pay-significantly-higher-fees-than-expected-due.sol);
[test/63177-h-11-takers-pay-significantly-higher-fees-than-expected-due_patch.sol](test/63177-h-11-takers-pay-significantly-higher-fees-than-expected-due_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_splitInflatesBorrowBase` (control, original code) | PASS: split base 4.02e18 vs full-range 2.00e18; token0 fee 0.190e18 vs 0.094e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `split inflates total borrow notionals`; split and full ledgers both book 320157164140765477 X and 355192886862353947 Y, equal fees |
| `test_patched_segmentBorrowsAddUpToFullRange` (functionality) | PASS: five different split points and the report's 11-node range [60..61500] sum exactly to the one-piece borrow; [60..61500] is within 1% of [0..61440]; wider ranges borrow more, empty ranges nothing; fee = rate x borrow |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed math. "Go to the fix" stops on the first segment's interval borrow.

## Sources

- [AuditVault #63177](https://github.com/Auditware/AuditVault/blob/main/findings/63177-h-11-takers-pay-significantly-higher-fees-than-expected-due.md)
- [Sherlock #452](https://github.com/sherlock-audit/2025-09-ammplify-judging/issues/452)
- Source: `src/walkers/Liq.sol` computeBorrows / segment storage
