# Uniswap hooks — a falling first tick leaves the sandwich cap unset

> **Vulnerability classes:** vuln/defi/sandwich-attack · vuln/logic/state-update

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/61376-asymmetric-first-in-block-swap-initialization-leads-to-stale_exp.sol](test/61376-asymmetric-first-in-block-swap-initialization-leads-to-stale_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61376-asymmetric-first-in-block-swap-initialization-leads-to-stale.md -->
<!-- date: 2025-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the back-run nets **49999999999999999998 wei of A** because the start-of-block cap was never armed |
| **Protocol** | OpenZeppelin `AntiSandwichHook` |
| **Vulnerable code** | The tick-copy loop runs only while `tick < tickAfter` |
| **Bug class** | The first swap stamps the block without copying ticks |
| **Finding** | OpenZeppelin — Uniswap Hooks v1.1.0 RC 1, April–May 2025 · id 61376 |
| **Report** | [OpenZeppelin Uniswap Hooks audit](https://blog.openzeppelin.com/openzeppelin-uniswap-hooks-v1.1.0-rc-1-audit) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61376-asymmetric-first-in-block-swap-initialization-leads-to-stale.md) |
| **Status** | Reproduced as a local constant-product pool with the same loop. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

The hook is supposed to cap later swaps in a block at the opening quote. It copies tick state only in `_after` of the first swap, and only for ticks strictly above the opening tick. It stamps `blockNumber` even when that loop does not run.

The pool starts at **1000 A / 1000 B**. The first swap sells **400 A**, so the tick falls. The copy loop does not run. `ticksReady` stays false.

The victim then sells **100 A** and receives **47619047619047619047 wei of B** instead of the opening quote of about **90.9 B**. The searcher sells the B from the front-run back into the pool and nets **49999999999999999998 wei of A**.

The control copies reserves in `_before` of the new block. The same back-run receives less A than it spent.

## The vulnerable code

```solidity
blockNumber = block.number;
// @> VULN: ticks are copied only when the first swap moves the tick up
for (int24 t = slot0Tick; t < tickAfter; t += TICK_SPACING) {
    snapA = pool.reserveA();
    snapB = pool.reserveB();
    ticksReady = true;
}
```

## Preconditions

- This swap is the first one in the block, so the checkpoint block does not match yet.
- The swap sells A and the tick decreases.
- A later swap in the same block would have been capped if `ticksReady` were true.

## Attack walkthrough

1. Sell **400 A** for B. The tick falls. The loop copies nothing. The block is stamped.
2. The victim sells **100 A** and receives **47619047619047619047 wei of B**.
3. Sell the front-run B back for A.
4. A balance increases by **49999999999999999998 wei**.
5. `ticksReady` is still false.

Control: the opening reserves are snapshotted before the first swap. The back-run's A out is below the **400 A** it spent.

## Diagrams

```mermaid
flowchart TD
  A["Pool opens at 1000 A and 1000 B"] --> B["First swap sells 400 A and the tick falls"]
  B --> C["The block is stamped and the upward loop copies nothing"]
  C --> D["Victim sells 100 A for about 47.6 B"]
  D --> E["Searcher sells the B back with no start-price cap"]
  E --> F["Searcher nets 49999999999999999998 wei of A"]
```

## Impact

The searcher extracts **49999999999999999998 wei of A** from a round trip that the opening quote would have made unprofitable. The victim's **100 A** sells for **47619047619047619047 wei of B** instead of the opening **90909090909090909090 wei of B**.

## Remediation

Snapshot slot0, liquidity, and the ticks around the opening tick inside `_beforeSwap` when the block changes, before any swap mutates the pool. Do not mark the block initialized until that snapshot exists.

## Sources

- [AuditVault finding 61376](https://github.com/Auditware/AuditVault/blob/main/findings/61376-asymmetric-first-in-block-swap-initialization-leads-to-stale.md)
- [OpenZeppelin Uniswap Hooks v1.1.0 RC 1](https://blog.openzeppelin.com/openzeppelin-uniswap-hooks-v1.1.0-rc-1-audit)

### Taxonomy

- `severity/high`
- `vuln/defi/sandwich-attack` · `vuln/logic/missing-state-update`

## Fix

**Snapshot the opening reserves in `_before`, before the first swap.** On a new block the hook now copies `snapA` and `snapB`, sets `ticksReady`, and stamps `blockNumber` before the swap runs. Storage layout and the swap interface stay the same. `_after` is unchanged; it no longer initializes the checkpoint because the block is already stamped. This is the fix OpenZeppelin shipped in the RC2 `AntiSandwichHook`, which records the start-of-block checkpoint in `_beforeSwap` ([source at 3e9fa22](https://github.com/OpenZeppelin/uniswap-hooks/blob/3e9fa228ec0f7fe05a95e09e25442466b459a712/src/general/AntiSandwichHook.sol)).

```diff
     function _before() internal {
-        if (blockNumber != block.number) slot0Tick = pool.tick();
+        if (blockNumber != block.number) {
+            slot0Tick = pool.tick();
+            // FIX: snapshot opening reserves before the first swap, independent of tick direction
+            snapA = pool.reserveA();
+            snapB = pool.reserveB();
+            ticksReady = true;
+            blockNumber = block.number;
+        }
     }
```

**Why it stops the exploit.** The first swap still sells 400 A and the tick falls. The opening 1000/1000 reserves were already copied in `_before`, so `ticksReady` stays true for the rest of the block. The back-run is then capped at `snapA * amountIn / (snapB + amountIn)` and returns 222222222222222222221 wei of A against 400 A spent. `gained = backA - FRONT` underflows, `run()` reverts, and the pool stays at 1000 A / 1000 B.

**Provenance.** The RC1 audit recommended initializing the full start-of-block snapshot in `_beforeSwap`. OpenZeppelin first moved checkpointing into `_beforeSwap` in [commit 6c93290](https://github.com/OpenZeppelin/uniswap-hooks/commit/6c9329003c37277f6d9d0ee1b854a4397a71d59e), but that commit still used the one-sided `tick < tickAfter` loop. The RC2 hook at 3e9fa22 snapshots slot0, ticks, and liquidity in `_beforeSwap` before the swap. This patch applies that start-of-block snapshot to the PoC hook.

**Verified with Foundry.** The patched copy of the PoC contracts is [patch/src/test/61376-asymmetric-first-in-block-swap-initialization-leads-to-stale.sol](patch/src/test/61376-asymmetric-first-in-block-swap-initialization-leads-to-stale.sol); [test/61376-asymmetric-first-in-block-swap-initialization-leads-to-stale_patch.sol](test/61376-asymmetric-first-in-block-swap-initialization-leads-to-stale_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_backrun_clears_about_50_A` (control, original code) | PASS: searcher nets 49999999999999999998 wei of A; victim receives 47619047619047619047 wei of B |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts on arithmetic underflow; searcher still holds 400 A; pool remains 1000/1000 |
| `test_patched_swapsStillWorkAndCapAtOpen` (honest swaps) | PASS: first 100 A fill returns 90909090909090909090 wei of B; reverse swap is capped at 83333333333333333332 wei of A |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed hook. "Go to the fix" stops on the `_before` snapshot that copies the opening reserves.
