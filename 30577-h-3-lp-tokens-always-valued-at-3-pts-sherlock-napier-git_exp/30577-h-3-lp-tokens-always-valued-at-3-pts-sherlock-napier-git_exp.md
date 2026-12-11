# Napier — base LP tokens are always valued at 3 PT

> **Vulnerability classes:** vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/30577-h-3-lp-tokens-always-valued-at-3-pts-sherlock-napier-git.md -->
<!-- date: 2024-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Napier |
| **Finding** | Sherlock 2024-01 H-3, AuditVault 30577 |
| **Vulnerable code** | `PoolMath.swapUnderlyingForExactBaseLpToken` |
| **Harm** | 10 base LP worth 60 DAI are sold for 30 DAI. The buyer keeps 30 DAI. Pool true value falls from 120 DAI to 90 DAI while the books stay at 60 DAI. |
| **Chain** | local synthetic (audited Ethereum contracts) |

**AuditVault taxonomy:** `lang/solidity` · `platform/sherlock` · `has/github` · `severity/high` · `sector/dex` · `sector/liquid-staking` · `sector/stable` · genome: `precision-loss` · `frontrun` · `fot-slippage` · `frontrun-exposure`

## TL;DR

Napier's AMM stores Curve tricrypto LP, not the three principal tokens themselves. The swap math multiplies every LP amount by `N_COINS` (3), because the pool was seeded 1:1:1:1. That is the right price only while Curve's virtual price is `1e18`. Fees raise the virtual price. Here it is `2e18`, so 1 LP claims 2 of each PT: 6 PT, which is 6 DAI at par. The pool still charges 3 DAI. Buying 10 LP costs 30 DAI and redeems for 60 DAI.

## The vulnerable code

The multiply is the audited line. `N_COINS` is 3.

```solidity
// @> VULN: frozen at 3 PT. Curve virtual price has grown, so 1 LP is worth more than 3 PT.
int256 internal constant N_COINS = 3;

netBaseLptToAccount = exactBaseLptOut.toInt256() * N_COINS;
```

`NapierPool._loadState` scales the reserve with the same constant: `totalBaseLptTimesN: totalBaseLpt * N_COINS`.

Fair form, which the control uses. It is the live PT basket, and it equals `N_COINS * get_virtual_price / 1e18`:

```solidity
underlyingIn = baseLptOut * tricrypto.basket() / tricrypto.totalSupply();
```

## Root cause

At the initial Curve deposit, one LP token is one PT of each of the three coins, so one LP is three PT. Curve's `get_virtual_price` starts at `1e18` and grows as trading fees increase the basket relative to LP supply. Napier never reads that price. Every later swap still pretends the LP is worth exactly three PT.

This reduction keeps the audited multiply and prices the PT-units at par (the zero-fee case of `calculateSwap` when the exchange rate is `1e18`). The logit curve is not the bug. The only wrong input is the frozen scale.

## Preconditions

The tricrypto holds three same-underlying principal tokens and its virtual price has moved off `1e18`. Here each coin balance is `200e18` and LP supply is `100e18`, so the virtual price is `2e18`. The Napier pool holds 20 of those LP and no DAI. The buyer has the 30 DAI the frozen quote asks for. PTs redeem 1:1 for DAI, which is the par assumption the `* 3` scale is there to express.

## Attack walkthrough

1. Curve's basket is 600 PT against 100 LP. `get_virtual_price` returns `2e18`. Ten LP claim 20 of each PT, which is 60 PT and 60 DAI. `10 * 3 * 2e18 / 1e18` is the same 60 DAI.
2. The attacker approves exactly 30 DAI. That is `fair - 30`.
3. `NapierPool` loads `totalBaseLptTimesN = 20 * 3 = 60` PT-units and asks `PoolMath` for the quote.
4. The vulnerable line sets `netBaseLptToAccount = 10e18 * 3 = 30e18`. At par that is a 30 DAI pull. The reserve cap of 60 PT-units lets it through.
5. The pool transfers 10 LP. The attacker burns them and receives 20 of each PT, 60 PT in total, then redeems those PTs for 60 DAI.
6. The attacker started with 30 DAI and ends with 60. Profit is 30 DAI. The pool now holds 10 LP plus 30 DAI. Books, which still mark LP at 3 DAI, stay at 60 DAI. True value falls from 120 DAI to 90 DAI.

## Diagrams

```mermaid
flowchart TD
    A["Curve virtual price is 2e18 so 10 LP is worth 60 DAI"] --> B["Attacker buys those 10 LP from Napier"]
    B --> C["VULN: PoolMath multiplies the LP amount by N_COINS"]
    C --> D["The quote is 30 DAI instead of 60 DAI"]
    D --> E["Pool pulls 30 DAI and sends the 10 LP"]
    E --> F["Attacker redeems the LP for 60 PT and 60 DAI"]
    F --> G["Attacker keeps 30 DAI and pool true value falls from 120 to 90"]
```

## Impact

Anyone who buys base LP from the pool pays the stale 3 PT price and redeems the LP on Curve for more. In this state the gap is one extra PT of each coin per LP, so 10 LP yields 30 DAI. The pool's internal books do not move: 20 LP marked at 3 is 60 DAI, and 10 LP marked at 3 plus the 30 DAI received is still 60 DAI. Marked to the basket, the same reserves fall from 120 DAI to 90 DAI. LPs of the Napier pool eat that loss. The other direction of the same bug underpays a seller who deposits LP the pool still marks at 3.

## Remediation

Scale LP into PT-units with the live virtual price, `amount * N_COINS * get_virtual_price / 1e18`, which is the current sum of the three PT balances per LP. The control charges 60 DAI for the same 10 LP. Redeeming them returns 60 DAI, profit is 0, and the pool's true value stays 120 DAI.

## Fix

**Scale base LP into PT by N_COINS times the live Curve virtual price.** `NapierPool` reads
`tricrypto.get_virtual_price()` when it loads the pool state, scales the LP reserve by
`N_COINS * virtualPrice / 1e18`, and passes the price to `PoolMath` in a new `PoolState.virtualPrice`
field. `PoolMath` converts the bought LP with `mulWadUp(exactBaseLptOut, virtualPrice * N_COINS)`
instead of `* N_COINS`. `N_COINS` stays 3, the pool's storage is unchanged, and
`NapierPool.swapUnderlyingForExactBaseLpToken` keeps its signature. `PoolMath`'s quote takes the
extended `PoolState`, and its helper `frozenScale` becomes `liveScale` with the price as an argument. This is the fix Napier shipped
(napierfi/v1-pool PR #159, [Sherlock issue #90](https://github.com/sherlock-audit/2024-01-napier-judging/issues/90)).

```diff
 struct PoolState {
     uint256 totalBaseLptTimesN;
     uint256 totalUnderlying18;
+    uint256 virtualPrice; // FIX: Tricrypto LP token virtual price, read live on every load
     uint256 scalarRoot;
...
-    // @> VULN: frozen at 3 PT. Curve virtual price has grown, so 1 LP is worth more than 3 PT.
+    // FIX: still 3 coins, but one LP is now N_COINS * virtualPrice / 1e18 PT, not a flat 3 PT.
     int256 internal constant N_COINS = 3;
 
-    /// Audited scale. `N_COINS` is an argument so viaIR cannot fold the multiply.
-    function frozenScale(uint256 exactBaseLptOut, int256 N_COINS) public pure returns (int256 netBaseLptToAccount) {
+    /// Live scale. `N_COINS` is an argument so viaIR cannot fold the multiply.
+    function liveScale(uint256 exactBaseLptOut, int256 N_COINS, uint256 virtualPrice) public pure returns (int256 netBaseLptToAccount) {
         // Note: sign is defined from the perspective of the swapper.
         // positive because the swapper is buying pt
-        // Note: Here we are multiplying by N_COINS because the swap formula is defined in terms of the amount of PT being swapped.
-        // BaseLpt is equivalent to 3 times the amount of PT due to the initial deposit of 1:1:1:1=pt1:pt2:pt3:Lp share in Curve pool.
-        // The constant above is the executed 3. This multiply is that scale: 10 LP becomes 30 PT-units.
-        netBaseLptToAccount = exactBaseLptOut.toInt256() * N_COINS;
-        // FIX: netBaseLptToAccount = exactBaseLptOut.toInt256() * N_COINS * virtualPrice / 1e18
+        // Note: Here we are multiplying by virtualPrice * N_COINS because the swap formula is defined in terms of the amount of PT being swapped.
+        // Basically BaseLpt is equivalent to more than 3 times the amount of PT due to the initial deposit of 1:1:1:1=pt1:pt2:pt3:Lp share in Curve pool.
+        // The LP token accrues trade fees on the Tricrypto pool and the virtual price's value would increase over time.
+        // FIX: mulWadUp(exactBaseLptOut, virtualPrice * N_COINS), rounded up so the buyer pays more underlying
+        netBaseLptToAccount = ((exactBaseLptOut * (virtualPrice * N_COINS.toUint256()) + 1e18 - 1) / 1e18).toInt256();
     }
...
-        int256 netBaseLptToAccount = this.frozenScale(exactBaseLptOut, N_COINS);
+        int256 netBaseLptToAccount = this.liveScale(exactBaseLptOut, N_COINS, pool.virtualPrice);
...
-        // NapierPool._loadState: totalBaseLptTimesN: totalBaseLpt * N_COINS
-        uint256 totalBaseLptTimesN = totalBaseLpt * N_COINS;
+        // NapierPool._loadState: totalBaseLptTimesN: totalBaseLpt * N_COINS * virtualPrice / WAD
+        uint256 virtualPrice = tricrypto.get_virtual_price(); // FIX: read the live LP price
+        uint256 totalBaseLptTimesN = totalBaseLpt * N_COINS * virtualPrice / 1e18;
         PoolState memory state = PoolState({
             totalBaseLptTimesN: totalBaseLptTimesN,
             totalUnderlying18: totalUnderlying,
+            virtualPrice: virtualPrice,
             scalarRoot: 0,
```

**Why it stops the exploit.** The attack buys 10 LP at the frozen 3 PT each and approves exactly
the 30 DAI that price asks for. With the fix the pool reads the virtual price 2e18, so the 10 LP
become 10 × 3 × 2 = 60 PT-units and the quote is 60 DAI, the same 60 DAI the LP redeem for on
Curve. The pool's `transferFrom` asks for 60 DAI against a 30 DAI allowance and reverts with
`allow`. The whole run is rolled back: the pool keeps its 20 LP (120 DAI of PT) and takes no DAI,
and the attacker keeps its 30 DAI with no LP and no profit.

**Provenance.** Sherlock's judging thread records that Napier fixed the issue in
napierfi/v1-pool PR #159 and that the Lead Senior Watson signed off. That repository is private,
but the fixed `v1-pool` is public in the follow-up contest repo
[sherlock-audit/2024-05-napier-update](https://github.com/sherlock-audit/2024-05-napier-update/tree/main/metapool-router/lib/v1-pool):
`PoolState` gains `virtualPrice`, `_loadState` sets `totalBaseLptTimesN` to
`totalBaseLpt * N_COINS * virtualPrice / WAD`, and `swapUnderlyingForExactBaseLpToken` uses
`FixedPointMathLib.mulWadUp(exactBaseLptOut, pool.virtualPrice * N_COINS)`. The patch applies the
same three changes to this PoC's reduced `PoolMath` and `NapierPool`. `mulWadUp` is written out
inline because the synthetic file has no `FixedPointMathLib`. The shipped fix also rounds the sell
direction (`swapExactBaseLpTokenForUnderlying`) down with `mulWadDown`; this PoC does not model the
sell path.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/30577-h-3-lp-tokens-always-valued-at-3-pts-sherlock-napier-git.sol](patch/src/test/30577-h-3-lp-tokens-always-valued-at-3-pts-sherlock-napier-git.sol);
[test/30577-h-3-lp-tokens-always-valued-at-3-pts-sherlock-napier-git_patch.sol](test/30577-h-3-lp-tokens-always-valued-at-3-pts-sherlock-napier-git_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_frozen_three_extracts_thirty_dai` (control, original code) | PASS: virtual price 2e18, 10 LP quoted at 30 DAI, redeemed for 60 DAI, profit 30 DAI, pool true value 120 to 90 DAI |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `allow`; pool keeps 20 LP and 0 DAI, attacker keeps 30 DAI, true value stays 120 DAI |
| `test_patched_buyAtLivePriceIsFair` (functionality) | PASS: an honest buyer pays 60 DAI for 10 LP, redeems 60 DAI, pool true value unchanged |
| `test_patched_unchangedAtInitialVirtualPrice` (functionality) | PASS: at virtual price 1e18 the quote is still 30 DAI for 10 LP, the old 3 PT per LP |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the multiply that now turns 10 LP into
60 PT-units.

## How to reproduce

```bash
cd 30577-h-3-lp-tokens-always-valued-at-3-pts-sherlock-napier-git_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/30577-h-3-lp-tokens-always-valued-at-3-pts-sherlock-napier-git.md
- Sherlock issue: https://github.com/sherlock-audit/2024-01-napier-judging/issues/90
- Contest repo: https://github.com/sherlock-audit/2024-01-napier
- `PoolMath.swapUnderlyingForExactBaseLpToken`: https://github.com/sherlock-audit/2024-01-napier/blob/main/v1-pool/src/libs/PoolMath.sol
- `NapierPool._loadState`: https://github.com/sherlock-audit/2024-01-napier/blob/main/v1-pool/src/NapierPool.sol
- Protocol fix noted in the finding: https://github.com/napierfi/v1-pool/pull/159
