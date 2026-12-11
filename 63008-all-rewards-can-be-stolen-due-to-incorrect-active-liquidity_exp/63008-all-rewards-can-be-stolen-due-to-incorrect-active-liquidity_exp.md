# Sorella L2 Angstrom — All rewards can be stolen via incorrect active liquidity at boundary ticks

> **Vulnerability classes:** vuln/arithmetic/underflow · vuln/logic/reward-calculation · reward-theft

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63008-all-rewards-can-be-stolen-due-to-incorrect-active-liquidity_exp.sol](test/63008-all-rewards-can-be-stolen-due-to-incorrect-active-liquidity_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63008-all-rewards-can-be-stolen-due-to-incorrect-active-liquidity.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `severity/high` · `sector/dex` · `platform/cyfrin` · `underflow` · `reward-calculation` · `reward-theft` · `known-pattern` · `integer-bounds` · `reward-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — attacker steals essentially all pending swap-tax rewards |
| **Protocol** | Sorella L2 Angstrom |
| **Vulnerable code** | `TickIterator::_advanceToNextDown` — compresses `(currentTick - 1)`, skipping boundary tick net liquidity |
| **Bug class** | Off-by-one tick iterator → understated active L → inflated growth-per-liquidity |
| **Finding** | Cyfrin 2025-10-01 Sorella L2 Angstrom v2.1 · #63008 · reporter **Giovanni Di Siena** |
| **Report** | [Cyfrin Sorella L2 Angstrom](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-01-cyfrin-sorella-l2-angstrom-v2.1.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63008-all-rewards-can-be-stolen-due-to-incorrect-active-liquidity.md) |
| **Status** | Audit finding — fixed in `c01b6c7`. Reproduced as a reduced local synthetic of the reward-theft math. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. When the current tick is an exact multiple of tick spacing at an upper liquidity bound `t1`, zero-for-one iteration should apply `liquidityNet[t1]` first.
2. `_advanceToNextDown` starts from `currentTick - 1`, so `t1` is skipped.
3. Active liquidity used for reward growth is understated; `cumulativeGrowthX128` is too large.
4. An attacker JIT-adds liquidity in `[t1 - s, t1)`, triggers the buggy credit path, and claims ~all rewards `R`.

---

## The vulnerable code

```solidity
function _advanceToNextDown(TickIteratorDown memory self) private view {
    // ...
    int24 cursor = fromTick - 1; // @> VULN: skips boundary tick when currentTick == t1
    // FIX: seed inclusive of boundary / apply net liquidity before advancing
}
```

---

## Root cause

Boundary-tick off-by-one in the down iterator. Liquidity that becomes active when leaving the upper bound is never folded into the reward growth denominator, so growth-per-unit-liquidity is inflated exactly in the window an attacker can occupy.

## Preconditions

- Current tick sits on (or is swapped to) an upper range boundary multiple of tick spacing.
- Non-zero pending rewards / swap tax to distribute.
- Attacker can add liquidity in the one-spacing range below the boundary and swap zero-for-one across it.

## Attack walkthrough

1. Honest LP holds wide-range liquidity; rewards accumulate to balance `R`.
2. Attacker moves tick to boundary `t1` and adds `L' ≈ L` on `[t1 - s, t1)`.
3. Zero-for-one reward credit uses understated active `L` (skips attacker net at `t1`).
4. Growth inside attacker range ≈ full inflated global growth → claim ≈ `R`.
5. Honest LP is left with little/no residual reward.

## Diagrams

```mermaid
flowchart TD
    A["Tick at upper boundary t1"] --> B["zeroForOneCreditRewards"]
    B --> C["_advanceToNextDown from t1-1"]
    C --> D["Skips liquidityNet at t1"]
    D --> E["Active L understated"]
    E --> F["growthDelta = tax / L too large"]
    F --> G["Attacker claims growthInside * L' ≈ R"]
```

## Impact

All pending rewards can be stolen at a profit (net of JIT/swap tax). Secondary impact: swaps can underflow on liquidity decrement when overlapping liquidity is insufficient.

## Fix

**Make the down tick iterator inclusive of the start tick.** `zeroForOneCreditRewards` now
seeds the down iterator with `tick + 1`, so when the credit starts exactly on a boundary tick the
iterator yields that tick and its `liquidityNet` is applied; the crossing guard accepts the start
tick (`next <= tick`). `_advanceToNextDown`, the storage layout and the external interface are
unchanged. This is the fix Sorella shipped
([l2-angstrom commit c01b6c7](https://github.com/SorellaLabs/l2-angstrom/commit/c01b6c7f6649514a5966151e632a45ad46b1ca4b)),
mapped onto this PoC's reduced model.

```diff
         // When sitting exactly on an upper boundary, Uniswap active L is 0 for ranges ending here.
         // The BUG: we fail to apply liquidityNet[tick] when stepping down from the boundary.
-        int24 next = _advanceToNextDown(tick);
+        int24 next = _advanceToNextDown(tick + 1); // FIX (c01b6c7): seed with tick + 1 so the iterator is inclusive of the start tick
 
         // CORRECT behavior would do: liquidity = liquidity.sub(liquidityNet[tick]) first when
         // crossing/starting at `tick` if it's initialized. Vulnerable path SKIPS that.
         // So if attacker added L' to [t1-s, t1) and we start at t1, L' is NOT added to `liquidity`
         // even though after crossing t1 it should be active for the growth calculation window.
 
         // Cross next tick(s) with wrong starting liquidity
-        if (initialized[next] && next < tick) {
+        if (initialized[next] && next <= tick) { // FIX: the start tick itself is now yielded and crossed
             // Apply net at next (direction down: subtract net)
             int128 net = liquidityNet[next];
```

**Why it stops the exploit.** The attack relies on the credit skipping tick 20, the upper bound of
the attacker's JIT range `[10,20)`: the iterator jumped to tick 10, active liquidity fell to 0 and
the growth per unit of liquidity became 1e39, so the attacker's position claimed the whole 2000 RWD
reward balance and the honest LP got nothing. With the fix the iterator returns tick 20, crossing it
adds the attacker's 1e18 to the honest 1e18, and the 1000 RWD tax is spread over 2e18: growth
500e18, so the attacker earns 500 RWD and the honest LP 500 RWD. The PoC's own check
`require(rewardsStolen > honestPending)` then fails and `run()` reverts with
`attacker out-earned honest LP`; no RWD is paid out.

**Provenance.** Sorella's commit c01b6c7 changes `TickIteratorLib.reset` to
`self.currentTick = startTick + 1`, because `_advanceToNextDown` searches strictly below
`currentTick`; Cyfrin verified the fix. The PoC's model has no `reset()`, so the same `+ 1` is
applied where it seeds the iterator, and its single-crossing guard `next < tick` is relaxed to
`next <= tick` so the now-yielded start tick is crossed. This is also Cyfrin's recommendation
(seed `reset()` with `currentTick + 1`).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63008-all-rewards-can-be-stolen-due-to-incorrect-active-liquidity.sol](patch/src/test/63008-all-rewards-can-be-stolen-due-to-incorrect-active-liquidity.sol);
[test/63008-all-rewards-can-be-stolen-due-to-incorrect-active-liquidity_patch.sol](test/63008-all-rewards-can-be-stolen-due-to-incorrect-active-liquidity_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_stealAllRewardsViaBoundaryTick` (control, original code) | PASS: attacker claims 2000 RWD, the honest LP's claim is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `attacker out-earned honest LP`; no RWD minted, no growth credited |
| `test_patched_attackOnlyEarnsProRataShare` (same steps, no final checks) | PASS: growth 500e18; attacker 500 RWD, honest LP 500 RWD |
| `test_patched_boundaryCreditSplitsProRata` (honest LPs on a boundary) | PASS: 1e18 and 3e18 of liquidity split a 100 RWD tax 25 / 75, exactly the tax paid out |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed iterator. "Go to the fix" stops on the `tick + 1` seed, after which
the walkthrough shows tick 20's net liquidity being applied.

## Sources

- [AuditVault finding #63008](https://github.com/Auditware/AuditVault/blob/main/findings/63008-all-rewards-can-be-stolen-due-to-incorrect-active-liquidity.md)
- [Cyfrin Sorella L2 Angstrom v2.1](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-01-cyfrin-sorella-l2-angstrom-v2.1.md)
- Reduced source: sorellaLabs/l2-angstrom @ `386baff` — `TickIterator::_advanceToNextDown`, `AngstromL2::_zeroForOneCreditRewards` (fix `c01b6c7`)
