# BMX — adjustToTick stops when nextTick equals the target

> **Vulnerability classes:** vuln/logic/incorrect-calculation · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62812-h-5-rangepooladjusttotick-desyncs-when-nexttick-tick-leading.md -->
<!-- date: 2025-09 -->

## Key info

| | |
|---|---|
| **Protocol** | BMX Deli Swap |
| **Finding** | Sherlock H-5, AuditVault 62812 |
| **Vulnerable code** | `RangePool.adjustToTick` |
| **Harm** | The gauge stores tick 60. The out-of-range position is paid 100e18. The in-range position is paid 0. |
| **Chain** | local synthetic |

## TL;DR

A swap from tick 90 lands on initialized tick 60. `nextInitializedTickWithinOneWord` returns 60. The break is `nextTick <= tick`, so 60 <= 60 leaves the loop before the cross. The gauge stores 60. Position `[60, 120)` is still in range and is minted 100e18. Position `[0, 60)` receives 0. Uniswap would store 59 after the cross. The control uses `nextTick < tick`, stores 59, and pays the 100e18 to the honest position.

## The vulnerable code

```solidity
(int24 nextTick, bool isInit) =
    this.nextInitializedTickWithinOneWord(currentTick, tickSpacing, true);
// @> VULN: nextTick == tick_ breaks, so tick 60 is not crossed
if (nextTick <= tick_) {
    break;
}
```

The fix breaks only when `nextTick < tick`, so equality still crosses and the active tick becomes `nextTick - 1`.

## Root cause

The gauge and the pool disagree on whether a price that sits on an initialized tick has crossed it. The `<=` break treats "arrived on the tick" as "stop before the tick". Fee payment then uses the wrong in-range position.

## Preconditions

Active tick starts at 90. Ticks 0, 60, and 120 are initialized. The attacker is `[60, 120)`. The honest LP is `[0, 60)`. The swap target is 60. One block. No warp.

## Attack walkthrough

1. The pool is configured at tick 90.
2. `onSwap(60)` calls `adjustToTick(60, 60)`.
3. The bitmap returns nextTick 60.
4. `60 <= 60` breaks. `crossed` stays false. The stored tick is 60.
5. `pay(100e18)` mints 100e18 to the attacker. The honest LP receives 0.

## Diagrams

```mermaid
flowchart TD
    A["Active tick is 90 and tick 60 is initialized"] --> B["Swap target is 60"]
    B --> C["nextTick is 60"]
    C --> D["VULN: 60 less than or equal to 60 breaks"]
    D --> E["Gauge stores 60 and pays 100e18 to the out-of-range position"]
```

## Impact

The attacker is paid 100e18 of fees. The honest in-range position is paid 0. The control stores tick 59, which is below 60, and pays the honest position 100e18.

## Remediation

Break only when `nextTick < tick`, and store the post-cross tick `nextTick - 1` when moving down.

## Fix

**Cross an initialized tick the price lands on, and store the post-cross tick.** `adjustToTick` breaks only when `nextTick < tick`, so a swap that ends exactly on initialized tick 60 crosses it, and a downward move that crossed its target stores `nextTick - 1`. Nothing else in `RangePool` changes (same storage, same functions). The `<` comparison is the fix BMX shipped for this finding ([deli-swap-contracts PR #19](https://github.com/morphex-labs/deli-swap-contracts/pull/19)).

```diff
-                // @> VULN: nextTick == tick_ breaks, so tick 60 is not crossed
-                if (nextTick <= tick_) {
+                // FIX: nextTick == tick_ is crossed, so the price on tick 60 leaves [60, 120)
+                if (nextTick < tick_) {
                     break;
                 }
```

```diff
-        tick = tick_;
+        tick = lte && currentTick < tick_ ? currentTick : tick_;
         liquidity = uint128(int128(uint128(liquidity)) + liquidityChange);
```

**Why it stops the exploit.** The swap targets tick 60 and the bitmap returns nextTick 60. `60 < 60` is false, so the loop crosses tick 60: its liquidityNet is removed, `crossed` becomes true and `currentTick` becomes 59. The gauge stores 59, so `[60, 120)` is out of range. The exploit's own check `landed == 60` reverts with `not desynced` before `pay`, and the attacker is paid nothing. Replaying the same steps without that check pays the 100e18 to the honest `[0, 60)` position and 0 to `[60, 120)`.

**Provenance.** BMX changed the break from `nextTick <= tick` to `nextTick < tick` in PR #19 (merge commit `577f901`); the finding's Mitigation section is empty. In BMX's library the target tick is the PoolManager's slot0 tick. This PoC's model passes the target tick 60 itself, so the patch also stores the post-cross tick when a downward move crossed its target. BMX wrote out that rule in commit [`a4c39a7`](https://github.com/morphex-labs/deli-swap-contracts/commit/a4c39a703efa90b80e086ea7bc3daaad0b2bee17) ("align setting final tick as in v4 pool.sol") and later went back to storing the slot0 tick. The `lte &&` guard keeps upward moves storing their target; the file's `RangePoolFixed` control does not have it.

**Verified with Foundry.** Patched source: [patch/src/test/62812-h-5-rangepooladjusttotick-desyncs-when-nexttick-tick-leading.sol](patch/src/test/62812-h-5-rangepooladjusttotick-desyncs-when-nexttick-tick-leading.sol). Test: [test/62812-h-5-rangepooladjusttotick-desyncs-when-nexttick-tick-leading_patch.sol](test/62812-h-5-rangepooladjusttotick-desyncs-when-nexttick-tick-leading_patch.sol).

```bash
cd 62812-h-5-rangepooladjusttotick-desyncs-when-nexttick-tick-leading_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pays_the_out_of_range_position` (control, original code) | PASS: the gauge stores tick 60, the attacker is paid 100e18, the honest LP 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `not desynced`, attacker paid 0; the same steps without the check store tick 59 and pay the honest LP 100e18 |
| `test_patched_swapInsideRangeKeepsTarget` (functionality) | PASS: a swap to 70 crosses nothing, stores 70, and pays `[60, 120)` |
| `test_patched_swapPastTickCrosses` (functionality) | PASS: a swap to 30 crosses 60, stores 30, and pays `[0, 60)` |
| `test_patched_upwardMoveStoresTarget` (functionality) | PASS: a move up from 90 to 100 stores 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" shows the `nextTick < tick_` comparison that lets the loop cross tick 60.

## How to reproduce

```bash
cd 62812-h-5-rangepooladjusttotick-desyncs-when-nexttick-tick-leading_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62812-h-5-rangepooladjusttotick-desyncs-when-nexttick-tick-leading.md
- Sherlock contest: https://audits.sherlock.xyz/contests/1154
- The break `if (nextTick <= tick)` is the line quoted from `RangePool.adjustToTick`. The fixed pool in `morphex-labs/deli-swap-contracts` compares the sqrt price and crosses when the price reaches the tick.
