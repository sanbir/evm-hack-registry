# Burve: Incorrect `cumulativeValue` in `LiqFacet::addLiq` mints too few shares

> **Vulnerability classes:** vuln/precision-loss · vuln/theft · vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the `cumulativeValue` accumulation of `LiqFacet::addLiq` is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-01-29.md -->

## Root cause

In Burve's [`LiqFacet::addLiq`](https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-01-29.md), the closure's total value `cumulativeValue` is the **denominator** of the share formula `shares = FullMath.mulDiv(addedBalance, totalShares, cumulativeValue)`. It is initialized to `tokenBalance` — the token reserve **after** the user's own deposit has been pulled in — instead of `preBalance[idx]`, the reserve **before** the deposit. The vulnerable lines, reproduced verbatim:

```solidity
uint256 addedBalance = tokenBalance - preBalance[idx];

@>  uint256 cumulativeValue = tokenBalance;

TokenRegistry storage tokenReg = Store.tokenRegistry();

for (uint256 i = 0; i < n; ++i) {
    if (i == idx) {
        continue;
    } else if (preBalance[i] != 0) {
        address otherToken = tokenReg.tokens[i];
        Edge storage e = Store.edge(token, otherToken);
        uint256 priceX128 = (token < otherToken) ? e.getInvPriceX128(tokenBalance, preBalance[i]) : e.getPriceX128(preBalance[i], tokenBalance);
        cumulativeValue += FullMath.mulX128(preBalance[i], priceX128, true);
    }
}

shares = AssetLib.add(recipient, cid, addedBalance, cumulativeValue);
```

Because `cumulativeValue` starts at `tokenBalance` (which already contains `addedBalance`), the denominator is inflated by exactly the user's own deposit. The numerator `addedBalance` is downscaled against a total value that double-counts the deposit, so the depositor is minted **fewer** shares than their contribution warrants. On withdrawal they recover less than they put in; the shortfall is silently diluted to the pre-existing LPs.

## Why it's exploitable here

Following the finding's worked example — a 3-token closure, every edge priced 1:1, 100 pre-existing LP shares:

1. The pool holds `10` of each token and a prior LP owns `100` shares. The victim adds `10` of token0, so `tokenBalance` becomes `20` and `addedBalance = 10`.
2. The bug sets `cumulativeValue = tokenBalance = 20`; the loop then adds the two other `10`-token reserves (`+10 +10`), giving a denominator of `40`. The correct start (`preBalance[idx] = 10`) would have yielded `30`.
3. `shares = mulDiv(10, 100, 40) = 25` — instead of the fair `10 * 100 / 30 ≈ 33`. Total shares rise to `125`.
4. The victim immediately withdraws all `25` shares: `25 / 125` of the pool value (`40`) = `8` token0 — a **2-token loss on a 10-token deposit**, pocketed by the existing LP as dilution.

The reproduction scales every quantity by `1e18`: the victim deposits `10e18`, is minted only `25e18` shares (not `~33e18`), withdraws `8e18`, and the harness asserts the exact `2e18` shortfall.

## Attack path

```mermaid
flowchart TD
  S0["Full-precision share math"]
  S1["Priced edges value reserves"]
  S2["The vulnerable LiqFacet"]
  S3["Pre-deposit reserves snapshotted"]
  S4["Denominator uses post-deposit balance"]
  H["Victim minted 25e18 not ~33e18 — recovers only 8e18 of 10e18"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3…`:

1. **L77** — Full-precision share math: The 512-bit mulDiv here computes shares as addedBalance × totalShares / denominator; an inflated denominator is exactly what mints too few shares.
2. **L160** — Priced edges value reserves: Store.edge returns each token pair's configured 1:1 price, which addLiq uses to convert the other pooled reserves into the deposit token's units.
3. **L202** — The vulnerable LiqFacet: LiqFacet reproduces Burve's addLiq share accounting verbatim, so the closure's total value is what decides how many shares a depositor is minted.
4. **L247** — Pre-deposit reserves snapshotted: Before the deposit is pulled in, addLiq records each prior reserve into preBalance and marks idx — preBalance[idx] is the value the denominator should use.
5. **L265** — Denominator uses post-deposit balance: Root cause: cumulativeValue is initialized to tokenBalance (the reserve after the deposit) not preBalance[idx], inflating the share denominator by addedBalance.
6. **L284** — addLiq mints the shares: addLiq feeds addedBalance and the inflated cumulativeValue into AssetLib.add, minting the victim 25e18 shares instead of the fair ~33e18.
7. **L325** — Withdrawal values the whole pool: On removeLiq the pool's full value is summed here and split pro-rata by shares, so the victim's shorted 25e18 shares redeem only 8e18 of their 10e18.
8. **L357** — Victim approves the facet: Setup: the victim grants LiqFacet an allowance so addLiq can pull the 10e18 token0 deposit into the closure's reserves.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 55209-c-02-incorrect-cumulativevalue-in-liqfacetaddliq-gives-less_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **deposit 10e18, receive only 25e18 shares (not ~33e18), withdraw 8e18 — a 2e18 loss diluted to existing LPs**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Initialize the share denominator from the pre-deposit reserve.** `cumulativeValue` is set from `preBalance[idx]`, the reserve of the deposited token before this deposit is pulled in, and `AssetLib.add` no longer requires `num == denom` when the closure has no shares. Storage layout and the external interface are unchanged. This is the fix Burve shipped in the fixes-review tree [e89ebff](https://github.com/itos-finance/Burve/blob/e89ebff2c7daafc98e94c66e4273e4c366949c76/src/multi/facets/LiqFacet.sol) (`LiqFacet`) and [Asset.sol](https://github.com/itos-finance/Burve/blob/e89ebff2c7daafc98e94c66e4273e4c366949c76/src/multi/Asset.sol).

```diff
         if (total == 0) {
-            require(num == denom, "NDE");
             shares = num;
         } else {
             shares = FullMath.mulDiv(num, total, denom);

-        cumulativeValue = tokenBalance; // @> VULN: must be preBalance[idx]; using post-deposit tokenBalance inflates denom -> user minted fewer shares
+        cumulativeValue = preBalance[idx]; // pre-deposit reserve, so the deposit itself is not in the share denominator
```

**Why it stops the exploit.** On the worked example the denominator was `tokenBalance` (20e18) plus the two other 10e18 reserves, 40e18, so `mulDiv(10e18, 100e18, 40e18)` minted 25e18 shares and a full withdrawal returned 8e18. It is now `preBalance[idx]` (10e18) plus those same two reserves, 30e18, so the mint is `33333333333333333333` shares. `Exploit.run` still requires 25e18 shares, reverts with `shares not the buggy 25e18`, and rolls the deposit, the withdrawal, and the shortfall mint back. The sink's balance stays 0. An honest deposit of 10e18 on the same pool withdraws `9999999999999999999` (1 wei of rounding). A first deposit into an empty closure mints 10e18 shares and withdraws 10e18.

**Provenance.** Pashov C-02 recommended both edits. The review tree `f059776` has `cumulativeValue = tokenBalance` and `require(num == denom, "NDE")`; the fixes-review tree `e89ebff` changes the initialization to `preBalance[idx]` and deletes that require. The patch applies those two edits to this reproduction. The same `Asset.sol` diff also rewrites `percentX256`; that change is unrelated and is not included. The equality check has to go with the denominator change: on an empty closure the corrected denominator is 0, so `num == denom` would reject the first deposit.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/55209-c-02-incorrect-cumulativevalue-in-liqfacetaddliq-gives-less.sol](patch/src/test/55209-c-02-incorrect-cumulativevalue-in-liqfacetaddliq-gives-less.sol);
[test/55209-c-02-incorrect-cumulativevalue-in-liqfacetaddliq-gives-less_patch.sol](test/55209-c-02-incorrect-cumulativevalue-in-liqfacetaddliq-gives-less_patch.sol)
runs the same `Exploit` against it.

```bash
cd 55209-c-02-incorrect-cumulativevalue-in-liqfacetaddliq-gives-less_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_incorrectCumulativeValue_shortsShares` (control, original code) | PASS: deposited 10e18, minted 25e18 shares, withdrew 8e18, shortfall 2e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `shares not the buggy 25e18`; sink balance 0; facet holds none of the three tokens |
| `test_patched_fairDepositWithdrawsAlmostAll` (functionality) | PASS: minted 33333333333333333333 shares and withdrew 9999999999999999999 |
| `test_patched_firstDepositMintsTheDeposit` (functionality) | PASS: a first deposit of 10e18 mints 10e18 shares and withdraws 10e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the assignment that now reads `preBalance[idx]`.
