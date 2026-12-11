# Super DCA: An attacker's unlisted duplicate DCA/USDC V4 pool (same hook) triggers the shared per-toke

> **Vulnerability classes:** vuln/theft · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63420-h-2-attackers-will-steal-rewards-from-legitimate-pools-by-ma.md -->

## Root cause

An attacker's unlisted duplicate DCA/USDC V4 pool (same hook) triggers the shared per-token reward accrual and captures the community donation, stealing 500e18 DCA (the community half of USDC's 1000e18 reward bucket) to the attacker EOA while the legitimately-listed pool receives 0.

```solidity
            : Currency.unwrap(key.currency0);

        // Calculate pending rewards from the external staking contract
        uint256 rewardAmount = staking.accrueReward(otherToken); // @> per-token bucket accrued (and reset) for ANY pool incl. an unlisted duplicate; NO pool-legitimacy check
        if (rewardAmount == 0) return;

```

## Why it's exploitable here

An attacker's unlisted duplicate DCA/USDC V4 pool (same hook) triggers the shared per-token reward accrual and captures the community donation, stealing 500e18 DCA (the community half of USDC's 1000e18 reward bucket) to the attacker EOA while the legitimately-listed pool receives 0.

## Attack path

```mermaid
flowchart TD
  S0["Position struct tick field"]
  S1["PoolManager sync interface"]
  S2["PoolManager settle interface"]
  S3["Route beforeAddLiquidity hook"]
  S4["Distribute and settle rewards"]
  H["An attacker's unlisted duplicate DCA/USDC V4 pool (same hook) triggers"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xe3a787a4e4…`:

1. **L55** — Position struct tick field: Setup: a Uniswap V4 position struct field (`tickUpper`) used by the hook's liquidity handling.
2. **L60** — PoolManager sync interface: Setup: declares the V4 PoolManager `sync` call used when settling token deltas.
3. **L61** — PoolManager settle interface: Setup: declares the V4 `settle` call that finalizes token payments in the hook flow.
4. **L263** — Route beforeAddLiquidity hook: Dispatches the add-liquidity hook — invoked for ANY pool sharing this hook, including the attacker's unlisted duplicate.
5. **L313** — Distribute and settle rewards: Handles reward distribution and settlement for the triggering pool, keyed only by the pool's tokens.
6. **L324** — Accrue reward by token only: Root cause: reward accrues for `otherToken` without verifying the pool is the registered/listed one, so an unlisted duplicate pool captures it.
7. **L366** — Return hook selector: Returns the expected hook selector to the PoolManager, completing the attacker-triggered add-liquidity callback.

## Fix

**Allow only one pool per DCA/token pair by requiring tickSpacing 60.** The gauge gets a
`REQUIRED_TICK_SPACING = 60` constant and a `SuperDCAGauge__InvalidTickSpacing` error, and
rejects any pool whose `tickSpacing` differs. The real gauge already required the DCA token in the
pair, the dynamic fee and itself as the hook, so `tickSpacing` was the only `PoolKey` field an attacker could change to open a
second pool on the same pair; with it pinned there is exactly one valid pool per DCA/token pair.
Nothing else changes: no storage variable is added or moved, and the hook interface is the same.
This is the fix Super DCA shipped ([super-dca-gauge PR #37](https://github.com/Super-DCA-Tech/super-dca-gauge/pull/37)).

```diff
     ISuperDCAStaking public staking;
+    int24 public constant REQUIRED_TICK_SPACING = 60; // FIX: Required tick spacing to prevent duplicate pools
+    error SuperDCAGauge__InvalidTickSpacing(); // FIX: thrown when a pool's tick spacing is not the required value
 
@@
     function _handleDistributionAndSettlement(PoolKey calldata key, bytes calldata hookData) internal {
+        // FIX: only the one pool per pair with REQUIRED_TICK_SPACING can use this hook (upstream: _beforeInitialize)
+        if (key.tickSpacing != REQUIRED_TICK_SPACING) revert SuperDCAGauge__InvalidTickSpacing();
         // Must sync the pool manager to the token before distributing tokens
         poolManager.sync(Currency.wrap(superDCAToken));
```

**Why it stops the exploit.** The theft needs a second DCA/USDC pool on the same hook, so that
adding liquidity to it triggers `staking.accrueReward(USDC)` and the community half of USDC's
shared bucket is donated to the attacker's pool. The attacker's pool differs from the listed one
only in `tickSpacing` (10 instead of 60). With the fix, its first add-liquidity call reverts with
`SuperDCAGauge__InvalidTickSpacing` before the accrual runs, and the revert rolls back the whole
run: the attacker ends with 0 DCA (500e18 on the original code) and no DCA is minted. With the
duplicate pool shut out, the listed pool's next liquidity change receives the full 500e18
community share and the developer the other 500e18.

**Provenance.** The finding recommended checking, inside `_handleDistributionAndSettlement`,
that the triggering pool is the listed one (the PoC's `SuperDCAGaugeFixed` control does that with
an `isListedPool` mapping). Super DCA chose a different fix: PR #37 (merge commit `0f14228`) makes
duplicate pools impossible by requiring `tickSpacing == 60` in `_beforeInitialize`, so a pool with
any other tick spacing cannot even be created with this hook. The patch adopts that fix with the
same constant, error name and check. One deviation: this reproduction's PoolManager double never
initializes pools, so the gauge's `_beforeInitialize` never runs here. The same check is therefore
placed at the top of `_handleDistributionAndSettlement`, which both liquidity callbacks run; the
result matches upstream (a pool with another `tickSpacing` can never use the hook).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63420-h-2-attackers-will-steal-rewards-from-legitimate-pools-by-ma.sol](patch/src/test/63420-h-2-attackers-will-steal-rewards-from-legitimate-pools-by-ma.sol);
[test/63420-h-2-attackers-will-steal-rewards-from-legitimate-pools-by-ma_patch.sol](test/63420-h-2-attackers-will-steal-rewards-from-legitimate-pools-by-ma_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/63420-h-2-attackers-will-steal-rewards-from-legitimate-pools-by-ma_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unlistedDuplicatePoolStealsPerTokenReward` (control, original code) | PASS: the duplicate pool takes the 500e18 community share, which ends at the attacker EOA; the listed pool gets 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `SuperDCAGauge__InvalidTickSpacing`; the attacker holds 0 DCA, no DCA is minted, the duplicate pool has no liquidity and no reward pot |
| `test_patched_duplicatePoolRejectedAndLegitPoolPaid` (attack steps, bucket seeded) | PASS: the duplicate pool's add reverts, USDC's 1000e18 bucket stays intact, then the listed pool receives the 500e18 community share (collected by its LP) and the developer 500e18 |
| `test_patched_addAndRemoveLiquidityStillWork` (functionality) | PASS: add and remove liquidity on the 60-tick-spacing pool still run the hook; removal donates 100e18 of a 200e18 bucket, and an accrual into an empty pool goes to the developer |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed gauge. "Go to the fix" stops on the attacker's first call into the
hook, where the `tickSpacing` check reverts before `accrueReward` runs.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63420-h-2-attackers-will-steal-rewards-from-legitimate-pools-by-ma_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **An attacker's unlisted duplicate DCA/USDC V4 pool (same hook) triggers the shared per-token reward accrual and captures the community donati**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
