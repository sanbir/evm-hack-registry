# LEND V2: cross-chain liquidation computes `maxLiquidatable` incorrectly

> **Vulnerability classes:** vuln/logic · vuln/dos · sector/cross-chain
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — `getMaxLiquidationRepayAmount` and the `borrowWithInterest` helper it calls are reproduced **verbatim** (the vulnerable line marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/578 -->

## Root cause

In [`Lend-V2/src/LayerZero/LendStorage.sol`](https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/LendStorage.sol#L573-L591), `getMaxLiquidationRepayAmount` sizes the cross-chain liquidation cap with `borrowWithInterest()`. That helper only sums cross-chain borrows that **originated from** the current chain; it never includes borrows whose **destination** is the current chain. So for a genuine inbound cross-chain debt the cap resolves to `0`. The vulnerable function, reproduced verbatim from the finding:

```solidity
function getMaxLiquidationRepayAmount(address borrower, address lToken, bool isSameChain)
    external
    view
    returns (uint256)
{
    uint256 currentBorrow = 0;

    currentBorrow += isSameChain
        ? borrowWithInterestSame(borrower, lToken)
@>      : borrowWithInterest(borrower, lToken);

    uint256 closeFactorMantissa = LendtrollerInterfaceV2(lendtroller).closeFactorMantissa();
    uint256 maxRepay = (currentBorrow * closeFactorMantissa) / 1e18;

    return maxRepay;
}
```

`borrowWithInterest()` iterates `crossChainCollaterals` but only accumulates an entry when `collaterals[i].destEid == currentEid && collaterals[i].srcEid == currentEid`. A cross-chain borrow whose destination is this chain has `srcEid != currentEid`, so it is filtered out, `currentBorrow` stays `0`, and `maxRepay = (0 * closeFactor) / 1e18 = 0`.

## Why it's exploitable here

Following the finding's worked example, with a 50% (`0.5e18`) close factor:

1. Alice has a real **$1,000** cross-chain borrow whose destination chain is Chain B (this chain); it **originated** on Chain A, so `srcEid = ChainA != currentEid`.
2. The position is underwater and should be liquidatable. A liquidator submits a valid **$500** repay on Chain B — exactly the 50% close-factor cap of the $1,000 debt.
3. `getMaxLiquidationRepayAmount(Alice, lToken, false)` calls `borrowWithInterest()`, which skips Alice's debt (its `srcEid` is not the current chain), so `currentBorrow = 0` and `maxLiquidationAmount = 0`.
4. The destination-chain cap check `require(repayAmount <= maxLiquidationAmount)` compares `500e18 <= 0` and reverts. The valid liquidation is permanently blocked and the bad debt cannot be cleared.

## Attack path

```mermaid
flowchart TD
  S0["Cross-chain collateral ledger"]
  S1["Only local-origin borrows summed"]
  S2["Inbound dest-chain debt filtered out"]
  S3["Enter liquidation cap calculation"]
  S4["Liquidation cap collapses to zero"]
  H["Valid $500 liquidation reverts — bad debt stuck"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b…`:

1. **L88** — Cross-chain collateral ledger: Setup: crossChainCollaterals records borrows whose destination is this chain, the inbound debt the liquidation cap must count but never will.
2. **L117** — Only local-origin borrows summed: borrowWithInterest's first branch sums a borrow only when its source chain equals the current chain, already biased toward locally-originated debt.
3. **L125** — Inbound dest-chain debt filtered out: The collateral branch counts a borrow only if it both started and ends on this chain, so an inbound cross-chain debt (srcEid != currentEid) is skipped.
4. **L141** — Enter liquidation cap calculation: The router enters getMaxLiquidationRepayAmount with isSameChain=false to size the cross-chain liquidation cap for the underwater borrower.
5. **L149** — Liquidation cap collapses to zero: Root cause: borrowWithInterest returns 0 for a cross-chain (dest-chain) borrow, so currentBorrow stays 0 and the whole liquidation cap collapses to zero.
6. **L153** — Close factor multiplies zero: closeFactorMantissa (50%) is read, but maxRepay = currentBorrow * closeFactor / 1e18 multiplies zero, so the cap stays 0.
7. **L164** — Router reverts valid liquidation: The router's require(repayAmount <= maxLiquidationAmount) checks 500e18 against 0 and reverts, permanently blocking a valid liquidation of real debt.

## Fix

**Size the cross-chain liquidation cap from the debt whose destination is this chain.** A new
view, `borrowWithInterestDest()`, sums with interest every `crossChainCollaterals` record whose
`destEid` is the current chain, and `getMaxLiquidationRepayAmount` calls it instead of
`borrowWithInterest()` when `isSameChain` is false. `borrowWithInterest()` itself, the same-chain
path, the storage layout and the existing interface are unchanged; the helper is appended after
`getMaxLiquidationRepayAmount` so the verbatim lines above it keep their numbers.

```diff
         // Calculate same-chain borrows with interest
-        currentBorrow += isSameChain ? borrowWithInterestSame(borrower, lToken) : borrowWithInterest(borrower, lToken); // @> VULN: cross-chain (dest-chain) borrows return 0 from borrowWithInterest, so maxRepay is 0 and valid liquidations revert
+        currentBorrow += isSameChain ? borrowWithInterestSame(borrower, lToken) : borrowWithInterestDest(borrower, lToken); // FIX: size the cap from the cross-chain borrows whose destination is this chain
 
         // Get close factor from lendtroller (typically 0.5 or 50%)
         uint256 closeFactorMantissa = LendtrollerInterfaceV2(lendtroller).closeFactorMantissa();
 
         // Calculate max repay amount (currentBorrow * closeFactor)
         uint256 maxRepay = (currentBorrow * closeFactorMantissa) / 1e18;
 
         return maxRepay;
+    }
+
+    // FIX: sum, with interest, every cross-chain collateral record whose destination is this chain,
+    // i.e. the cross-chain debt that is owed (and liquidated) here, wherever it originated.
+    function borrowWithInterestDest(address borrower, address _lToken) public view returns (uint256) {
+        address _token = lTokenToUnderlying[_lToken];
+        uint256 borrowedAmount;
+
+        Borrow[] memory collaterals = crossChainCollaterals[borrower][_token];
+        for (uint256 i = 0; i < collaterals.length; i++) {
+            if (collaterals[i].destEid == currentEid) {
+                borrowedAmount +=
+                    (collaterals[i].principle * LTokenInterface(_lToken).borrowIndex()) / collaterals[i].borrowIndex;
+            }
+        }
+        return borrowedAmount;
     }
```

**Why it stops the exploit.** The block came from `borrowWithInterest()` skipping Alice's
inbound record (`srcEid` 1, `destEid` 2 on chain 2), so the cap was `0`. The new helper keeps
that record because its destination is this chain: `1000e18 * 1e18 / 1e18 = 1000e18`, so the cap
is `1000e18 * 0.5e18 / 1e18 = 500e18`. The router's check `500e18 <= 500e18` passes and the valid
liquidation is no longer rejected; a repay of `500e18 + 1` is still refused by the close factor.
The same `run()` then reverts with `cap not miscalculated to zero`, and nothing is marked at the
harm sink.

**Provenance.** This follows the Sherlock issue's mitigation
([#578](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/578)): a new
function that aggregates the cross-chain collaterals whose destination is the current chain, used
instead of `borrowWithInterest()` for the cross-chain cap. LEND confirmed the issue and Sherlock
lists fix commit `tenfinance/Lend-V2@81c6354`, but that repository is private, so the shipped code
could not be compared; the patch implements the recommendation. `borrowWithInterest()` is left as
it is because its other callers rely on its local-origin semantics.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58377-lend-cross-chain-liquidation-computes-maxliquidatable-incorrectly.sol](patch/src/test/58377-lend-cross-chain-liquidation-computes-maxliquidatable-incorrectly.sol);
[test/58377-lend-cross-chain-liquidation-computes-maxliquidatable-incorrectly_patch.sol](test/58377-lend-cross-chain-liquidation-computes-maxliquidatable-incorrectly_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_crossChainLiquidationBlocked` (control, original code) | PASS: real debt 1000e18, cap 0, the 500e18 liquidation is blocked, 500e18 marked at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `cap not miscalculated to zero`; cap 500e18, the 500e18 liquidation passes, 500e18 + 1 is rejected, sink balance 0 |
| `test_patched_crossChainCapCountsDestChainDebt` (functionality) | PASS: no debt gives cap 0; an inbound 1000e18 debt at borrow index 1.1e18 gives 1100e18 owed and cap 550e18; a record for another destination chain is ignored; `borrowWithInterest()` and the same-chain path are unchanged |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `LendStorage`. "Go to the fix" stops on the cap line that now calls
`borrowWithInterestDest`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58377-lend-cross-chain-liquidation-computes-maxliquidatable-incorrectly_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **a real $1,000 cross-chain debt whose destination is this chain yields `maxLiquidationAmount = 0`, so a valid $500 liquidation reverts and the underwater position stays un-liquidatable**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
