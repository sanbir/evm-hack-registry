# NUTS Finance: Because rebase()'s oldD>newD branch never syncs balances/totalSupply

> **Vulnerability classes:** vuln/theft · vuln/locked-funds · vuln/access-control
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62662-buffer-drainage-through-repeated-rebase-calls-due-to-stale-s.md -->

## Root cause

Because rebase()'s oldD>newD branch never syncs balances/totalSupply, 3 permissionless calls each recompute the same 100-unit gap and drain the poolToken buffer 3x (300 destroyed) vs 100 for one legitimate call — a value-destruction DoS of LP-holder-owned buffer value.

```solidity

        if (oldD == newD) {
            return 0;
        } else if (oldD > newD) {
            poolToken.removeTotalSupply(oldD - newD, true, true); // @> drains buffer but never updates `balances`/`totalSupply`, so the SAME gap re-triggers every call
            return 0;
```

## Why it's exploitable here

Because rebase()'s oldD>newD branch never syncs balances/totalSupply, 3 permissionless calls each recompute the same 100-unit gap and drain the poolToken buffer 3x (300 destroyed) vs 100 for one legitimate call — a value-destruction DoS of LP-holder-owned buffer value.

## Attack path

```mermaid
flowchart TD
  S0["Scale balance by feed decimals"]
  S1["Normalize balance by precision"]
  S2["oldD>newD branch never syncs state"]
  S3["Mark reserves non-empty"]
  S4["Newton loop for invariant D"]
  H["Because rebase()'s oldD>newD branch never syncs balances/totalSupply, "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L187** — Scale balance by feed decimals: Divides each token's balance by its exchange-rate provider's decimals to bring it to a common scale.
2. **L188** — Normalize balance by precision: `_balances[i]` is rescaled by `precisions[i]` so all tokens share one fixed-point basis before computing the invariant `D`.
3. **L194** — oldD>newD branch never syncs state: Root-cause bug: this drain branch burns the D gap from the buffer but never writes back `balances`/`totalSupply`, so each repeat `rebase()` redrains the same gap.
4. **L219** — Mark reserves non-empty: Sets `allZero=false` once a non-zero reserve is seen while computing `D`.
5. **L230** — Newton loop for invariant D: Iterates up to 255 times to converge the StableSwap invariant `D` from the current balances.
6. **L273** — Wire pool token list: Setup: constructor stores the pool's `tokens` array.
7. **L274** — Wire per-token precisions: Setup: constructor stores each token's `precisions` scaling factor.

## Fix

**Record the new invariant before taking a loss from the buffer.** In the `oldD > newD` branch,
`rebase()` now stores `balances = _balances` and `totalSupply = newD` before it calls
`removeTotalSupply`, as the gain branch already did. Nothing else changes: no new state, same
interface, `rebase()` stays permissionless. This is the fix NUTS Finance shipped
([tapio-eth commit 46eb22ba](https://github.com/nutsfinance/tapio-eth/commit/46eb22ba42643a9b3480b59edf1d54f1451b515b),
"fix: prevent buffer drainage").

```diff
         if (oldD == newD) {
             return 0;
         } else if (oldD > newD) {
-            poolToken.removeTotalSupply(oldD - newD, true, true); // @> drains buffer but never updates `balances`/`totalSupply`, so the SAME gap re-triggers every call
+            balances = _balances;
+            totalSupply = newD;
+            poolToken.removeTotalSupply(oldD - newD, true, true);
             return 0;
         } else {
```

**Why it stops the exploit.** The attack relies on the stored `totalSupply` staying at 1000 while
the live invariant is 900, so every call finds the same 100-unit gap. With the fix the first call
stores `totalSupply = 900` and takes 100 from the buffer (1000 -> 900, 100 booked as bad debt); the
second and third calls see `oldD == newD` and return 0. The buffer pays the loss once, 100 instead
of 300, so the PoC's own check `require(buggyBufferDrained == REBASE_CALLS * gapPerCall)` reverts
with `buggy must drain per-call` and the run is rolled back.

**Provenance.** MixBytes recommended updating `balances` and `totalSupply` in this branch and,
optionally, access control or a cooldown on `rebase()`. The protocol shipped only the state update,
written before the `removeTotalSupply` call; the patch applies those two lines verbatim and drops
the PoC's `@>` marker comment from the call line.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62662-buffer-drainage-through-repeated-rebase-calls-due-to-stale-s.sol](patch/src/test/62662-buffer-drainage-through-repeated-rebase-calls-due-to-stale-s.sol);
[test/62662-buffer-drainage-through-repeated-rebase-calls-due-to-stale-s_patch.sol](test/62662-buffer-drainage-through-repeated-rebase-calls-due-to-stale-s_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_repeatedRebaseDrainsBufferPerCall` (control, original code) | PASS: three `rebase()` calls drain 300 from the buffer, 1000 -> 700 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buggy must drain per-call`; three direct calls leave the buffer at 900 (100 drained once), `totalSupply` 900 |
| `test_patched_rebaseLossThenGain` (functionality) | PASS: a loss is covered once (buffer 900, bad debt 100); a 150 gain returns 150, repays the bad debt (buffer back to 1000) and sets `totalSupply` to 1050; a further call is a no-op |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the first `rebase()` where the loss
branch now stores the new `balances` and `totalSupply`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62662-buffer-drainage-through-repeated-rebase-calls-due-to-stale-s_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Because rebase()'s oldD>newD branch never syncs balances/totalSupply, 3 permissionless calls each recompute the same 100-unit gap and drain **. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
