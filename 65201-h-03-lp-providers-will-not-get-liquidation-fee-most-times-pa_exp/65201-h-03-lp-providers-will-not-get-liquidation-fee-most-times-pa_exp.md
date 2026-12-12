# Ostium: A 3 USDC liquidation fee routed via OstiumVault.receiveAssets enters the vault's USDC bala

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting · vuln/price
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65201-h-03-lp-providers-will-not-get-liquidation-fee-most-times-pa.md -->

## Root cause

A 3 USDC liquidation fee routed via OstiumVault.receiveAssets enters the vault's USDC balance but sinks into accPnlPerToken with no share-price update; when net trader PnL is negative the clamp in updateShareToAssetsPrice() neutralizes it, so the sole LP's claimable value stays flat (0 delta) while the fixed reward path raises it by the full 3 USDC — 3 LOCKED-USDC of LP reward is stuck/unclaimable

```solidity
        dailyAccPnlDeltaPerToken -= accPnlDelta;
        totalClosedPnl -= assets.toInt256();

        // [dropped: tryResetDailyAccPnlDelta(); tryNewSettlement();]
        emit AssetsReceived(sender, user, assets);
    }
```

## Why it's exploitable here

A 3 USDC liquidation fee routed via OstiumVault.receiveAssets enters the vault's USDC balance but sinks into accPnlPerToken with no share-price update; when net trader PnL is negative the clamp in updateShareToAssetsPrice() neutralizes it, so the sole LP's claimable value stays flat (0 delta) while the fixed reward path raises it by the full 3 USDC — 3 LOCKED-USDC of LP reward is stuck/unclaimable.

## Attack path

```mermaid
flowchart TD
  S0["Setup: uint-to-int cast helper"]
  S1["Trader-PnL accumulator threshold"]
  S2["Set used PnL accumulator"]
  S3["Compute PnL clamp ceiling"]
  S4["Correct LP-reward accrual path"]
  H["A 3 USDC liquidation fee routed via OstiumVault.receiveAssets enters t"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L68** — Setup: uint-to-int cast helper: Setup: `toInt256` casts unsigned amounts to signed for the PnL accounting; a helper, not the bug.
2. **L132** — Trader-PnL accumulator threshold: Declares `accPnlPerTokenThreshold`, the signed PnL accumulator into which the liquidation fee is wrongly folded instead of LP rewards.
3. **L166** — Set used PnL accumulator: Stores `accPnlPerTokenUsed`, the value the share-price clamp reads when deciding whether the routed fee lifts LP value.
4. **L174** — Compute PnL clamp ceiling: `maxAccPnlPerToken` gives the cap that neutralizes the routed fee when net trader PnL is negative, so LP value stays flat.
5. **L202** — Correct LP-reward accrual path: The fixed path credits the fee into `accRewardsPerToken`, raising every LP's claimable value — the accumulator the buggy route skips.
6. **L220** — Fee enters vault as PnL: `receiveAssets` emits after depositing the 3 USDC fee into the PnL accumulator, so no share-price update ever rewards the LP.
7. **L232** — Convert shares to LP assets: `convertToAssets` computes LP claimable value, which stays flat because the fee never lifted the share price.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 65201-h-03-lp-providers-will-not-get-liquidation-fee-most-times-pa_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A 3 USDC liquidation fee routed via OstiumVault.receiveAssets enters the vault's USDC balance but sinks into accPnlPerToken with no share-pr**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Credit the liquidation fee to LP rewards and update the share price.** In this model
`OstiumVault.receiveAssets` carries only the liquidation fee, so the patch makes it do what
`distributeReward()` does: add the fee to `accRewardsPerToken` and call
`updateShareToAssetsPrice()` at once, instead of booking the fee as a trader loss in
`accPnlPerToken`. The storage layout, the function signature and the `AssetsReceived` event
are unchanged; the rest of the file is byte-for-byte the vulnerable one.

```diff
         address sender = msg.sender;
         SafeERC20.safeTransferFrom(_assetIERC20(), sender, address(this), assets);
 
-        int256 accPnlDelta = (assets * PRECISION_18 / totalSupply()).toInt256();
-        accPnlPerToken -= accPnlDelta; // @> liquidation fee sunk into accPnlPerToken (not accRewardsPerToken) with no share-price update; when trader net PnL is negative the clamp in updateShareToAssetsPrice() neutralizes it, so the LP share price never rises
+        // FIX: the liquidation fee is an LP reward, not a trader loss: credit it the way distributeReward() does
+        accRewardsPerToken += assets * PRECISION_18 / totalSupply(); // FIX: reward accumulator, not accPnlPerToken
+
+        updateShareToAssetsPrice(); // FIX: share price rises now, whatever the sign of trader PnL
 
-        dailyAccPnlDeltaPerToken -= accPnlDelta;
-        totalClosedPnl -= assets.toInt256();
 
         // [dropped: tryResetDailyAccPnlDelta(); tryNewSettlement();]
         emit AssetsReceived(sender, user, assets);
```

**Why it stops the exploit.** The fee was lost because it went into `accPnlPerToken`, whose
negative part `updateShareToAssetsPrice()` clamps to zero, so with traders in loss
(`accPnlPerToken = -0.1e18`) neither the fee nor the later settlement moved the share price.
The patched vault adds 3 USDC × 1e18 / 1000e6 shares = 3e15 to `accRewardsPerToken`, a term the
price formula never clamps, and reprices immediately: the price becomes 1.003e18 and the sole
LP's 1000 shares are worth 1003 USDC instead of 1000. The run's check that the LP's value stayed
flat (`buggy: LP claimable value must be unchanged`) now reverts, the whole run rolls back, and
no LOCKED-USDC is marked at the sink.

**Provenance.** Pashov Audit Group's H-03
([report](https://github.com/pashov/audits/blob/master/team/md/Ostium-security-review_2025-09-14.md))
recommends distributing the liquidation fee with `distributeReward()`. Ostium acknowledged the
finding and did not ship a fix: in the public `0xOstium/smart-contracts-public` code (commit
8390ce4, the commit this PoC inlines) `TradingCallbacksLib` still sends the fee with
`vault.receiveAssets(liquidationFee, trade.trader)`. In Ostium the change belongs at that call
site, because `receiveAssets` also books ordinary trader losses sent to the vault; this
reproduction has no trading layer and its `receiveAssets` carries only the fee, so the patch
applies the reward path inside it (as the PoC's own `OstiumVaultFixed` control does). The
trader-PnL bookkeeping (`accPnlPerToken`, `dailyAccPnlDeltaPerToken`, `totalClosedPnl`) is not
touched for the fee, matching `distributeReward()`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65201-h-03-lp-providers-will-not-get-liquidation-fee-most-times-pa.sol](patch/src/test/65201-h-03-lp-providers-will-not-get-liquidation-fee-most-times-pa.sol);
[test/65201-h-03-lp-providers-will-not-get-liquidation-fee-most-times-pa_patch.sol](test/65201-h-03-lp-providers-will-not-get-liquidation-fee-most-times-pa_patch.sol)
runs the same `Exploit` against it.

```bash
cd 65201-h-03-lp-providers-will-not-get-liquidation-fee-most-times-pa_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_liquidationFeeStuck_lpValueUnchanged` (control, original code) | PASS: the vault holds the 3 USDC fee, the LP's value stays 1000 USDC, 3 LOCKED-USDC marked at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buggy: LP claimable value must be unchanged`; on the same state the LP's value goes from 1000 to 1003 USDC |
| `test_patched_feePaidImmediatelyProRata` (functionality) | PASS: with two LPs each gets 1.5 USDC at once, without a settlement; trader PnL, daily delta and closed PnL unchanged |
| `test_patched_matchesDistributeRewardWithTradersInProfit` (functionality) | PASS: with traders in profit the LP's value goes from 950 to 953 USDC, the same price and reward accumulator as `distributeReward()` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the line that credits the fee to
`accRewardsPerToken`.
