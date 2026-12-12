# Myriad: An oracle-voided market (outcome -1) resolves without setting voidedPayouts

> **Vulnerability classes:** vuln/locked-funds · vuln/price
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65418-oracle-void-outcome-leaves-predictionmarketv3managerclobvoid.md -->

## Root cause

An oracle-voided market (outcome -1) resolves without setting voidedPayouts, so every position holder's collateral (1e18) is permanently frozen in ConditionalTokens because redeemVoided reverts on require(0+0==1e18).

```solidity

        (int256 outcome, bool resolved) = IMarketOracle(market.oracle).getResult(marketId);
        require(resolved, "oracle: not resolved");
        require(outcome == 0 || outcome == 1 || outcome == -1, "invalid outcome"); // @> accepts -1 (VOIDED) but never sets voidedPayouts[marketId], leaving it [0,0]

        market.resolvedOutcome = outcome; // can be -1
```

## Why it's exploitable here

An oracle-voided market (outcome -1) resolves without setting voidedPayouts, so every position holder's collateral (1e18) is permanently frozen in ConditionalTokens because redeemVoided reverts on require(0+0==1e18).

## Attack path

```mermaid
flowchart TD
  S0["Store market collateral"]
  S1["Void outcome accepted, no payout set"]
  S2["Save resolved outcome"]
  S3["Payouts must sum to 1e18"]
  S4["Load market from storage"]
  H["An oracle-voided market (outcome -1) resolves without setting voidedPa"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L139** — Store market collateral: Setup: records the market's collateral token at creation.
2. **L149** — Void outcome accepted, no payout set: Root cause: resolution accepts void outcome `-1` as valid, but the void branch never sets `voidedPayouts`, leaving a voided market with no redeemable payout.
3. **L151** — Save resolved outcome: Stores the resolved outcome (including `-1`) yet writes no payout split for the void case.
4. **L162** — Payouts must sum to 1e18: Redemption requires payouts sum to `1e18`; for a void market both are 0, so `0+0==1e18` fails and `redeemVoided` reverts.
5. **L173** — Load market from storage: Setup: loads the target `Market` from storage during resolve/redeem.
6. **L192** — Fixed manager variant: Setup: the corrected manager contract used for comparison.
7. **L208** — Markets storage mapping: Setup: maps each `marketId` to its `Market` record.

## Fix

**Reject the oracle's void outcome (-1) in resolveMarket.** `resolveMarket` now accepts only the oracle outcomes `0` and `1` and reverts with `oracle: invalid outcome` on `-1`, so a void can only happen through `adminVoidMarket`, which writes payout ratios that sum to 1e18. Nothing else changes: same storage layout, same interface. This is the fix Myriad shipped ([Polkamarkets commit 9169487](https://github.com/Polkamarkets/polkamarkets-js/commit/91694876d3bad218a20d5e3474becfe8e482a610), "fix(clob03): oracle voided outcome").

```diff
         (int256 outcome, bool resolved) = IMarketOracle(market.oracle).getResult(marketId);
         require(resolved, "oracle: not resolved");
-        require(outcome == 0 || outcome == 1 || outcome == -1, "invalid outcome"); // @> accepts -1 (VOIDED) but never sets voidedPayouts[marketId], leaving it [0,0]
+        require(outcome == 0 || outcome == 1, "oracle: invalid outcome"); // FIX: -1 (VOIDED) rejected; voids go through adminVoidMarket, which sets voidedPayouts
 
-        market.resolvedOutcome = outcome; // can be -1
+        market.resolvedOutcome = outcome; // 0 or 1 only
         market.state = MarketState.resolved;
```

**Why it stops the exploit.** The harm needs the market to end up resolved with `resolvedOutcome = -1` while `voidedPayouts` is still `[0, 0]`, so that `ConditionalTokens.redeemVoided` fails its `0 + 0 == 1e18` check forever. With the fix, the oracle's `-1` makes `resolveMarket` revert with `oracle: invalid outcome` before anything is written, so the market is never resolved as void with empty payouts. In the PoC's `run()` the revert rolls the whole run back: 0 LOCKED-COLL is marked instead of 1e18. On the same state the market stays unresolved (outcome `-3`), an admin void with `[0.5e18, 0.5e18]` payouts succeeds, and the holder redeems the full 1e18 deposit.

**Provenance.** Cyfrin's report (Myriad CLOB v2.0, 2026-03-13) recommended exactly this check; Myriad shipped it verbatim in commit 9169487 and Cyfrin verified that oracle outcome `-1` now reverts. The patch copies the shipped `require`; the only other change is the stale `// can be -1` comment on the next line.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65418-oracle-void-outcome-leaves-predictionmarketv3managerclobvoid.sol](patch/src/test/65418-oracle-void-outcome-leaves-predictionmarketv3managerclobvoid.sol);
[test/65418-oracle-void-outcome-leaves-predictionmarketv3managerclobvoid_patch.sol](test/65418-oracle-void-outcome-leaves-predictionmarketv3managerclobvoid_patch.sol)
runs the same `Exploit` against it. The control is the PoC's own test, [test/65418-oracle-void-outcome-leaves-predictionmarketv3managerclobvoid_exp.sol](test/65418-oracle-void-outcome-leaves-predictionmarketv3managerclobvoid_exp.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_oracleVoidFreezesCollateral` (control, original code) | PASS: `redeemVoided` reverts, 1e18 collateral frozen in `ConditionalTokens`, `getVoidedPayouts` returns `(0, 0)` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `oracle: invalid outcome`; 0 LOCKED-COLL marked, nothing frozen; after `adminVoidMarket` the holder redeems the full 1e18 |
| `test_patched_oracleYesNoStillResolve` (functionality) | PASS: oracle outcomes `0` and `1` still resolve, a second resolve reverts with `resolved`, outcome `5` and an unresolved oracle are still rejected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed manager. "Go to the fix" stops on the `require` in `resolveMarket` that now rejects the oracle's `-1`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 65418-oracle-void-outcome-leaves-predictionmarketv3managerclobvoid_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **An oracle-voided market (outcome -1) resolves without setting voidedPayouts, so every position holder's collateral (1e18) is permanently fro**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
