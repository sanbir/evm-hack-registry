# Ajna Finance — self-controlled liquidation via `bucketTake` / `take` accounting

> **Vulnerability classes:** vuln/logic/liquidation-logic · vuln/oracle/missing-validation · vuln/logic/missing-check

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Source test: [test/AjnaFinance_exp.sol](test/AjnaFinance_exp.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$775K campaign across 7 Ajna ERC20 pools. This PoC is the cbETH/WETH instance: **48.127 cbETH** seized for **~3.47 WETH** paid, net **44.653 ETH-equivalent** (~$124.8K) [output.txt](output.txt) |
| **Vulnerable contract** | Ajna ERC20Pool (cbETH/WETH) — [`0xad24FC773e125Edb223C38a39657cB64bc7C178e`](https://etherscan.io/address/0xad24FC773e125Edb223C38a39657cB64bc7C178e) (logic impl [`0x05bB4F63…21`](https://etherscan.io/address/0x05bB4F6362B02F17C1A3F2B047A8b23368269A21)) |
| **Attacker EOA** | [`0x6F2f5236b10FE7162Da077A2779f8b5f04b7827e`](https://etherscan.io/address/0x6F2f5236b10FE7162Da077A2779f8b5f04b7827e) |
| **Attacker-controlled borrower** | [`0x02D329Ebb1DA079A89988366b777aF300DB96F5f`](https://etherscan.io/address/0x02D329Ebb1DA079A89988366b777aF300DB96F5f) |
| **Attack tx** | [`0x12dfde527ef62882bfabb64362c9ae0e6bfb628363bd298d0d0956c9a114e4f5`](https://etherscan.io/tx/0x12dfde527ef62882bfabb64362c9ae0e6bfb628363bd298d0d0956c9a114e4f5) (block **25,854,888**) |
| **Chain / block / date** | Ethereum / fork **25,854,887** (attack−1) / 2026-08-28 |
| **Compiler** | Ajna ERC20Pool (verified Solidity 0.8.18-era pool impl) |
| **Bug class** | Oracle-free liquidation: an attacker who owns both the underwater borrower *and* the taker/lender shapes internal bucket prices and walks out with more collateral than quote paid |

---

## TL;DR

Ajna is permissionless and **oracle-free by design**. Auction and bucket prices come only from the pool's own Fenwick/bucket state. An attacker who controls **both sides** of a liquidation — its own over-leveraged borrower *and* the taker that liquidates it — can `bucketTake` that borrower against a bucket whose quote deposit the attacker also owns, repay most of the debt at a self-chosen internal price, `removeCollateral` the awarded LP, `take` the residual, then as the borrower `repayDebt(..., collateralAmountToPull, taker, ...)` and pull the freed collateral out.

On this cbETH/WETH pool the standing state at the fork already had borrower `0x02D329` in an active Dutch auction (debt **49.36 WETH**, collateral **48.13 cbETH**) and Fenwick bucket **2000** holding **~49.34 WETH** of the attacker's own deposit. After `bucketTake` + `take` + `repayDebt` the taker holds **48.127 cbETH** having spent only **~3.47 WETH**. Net **44.653 ETH-eq**. Same pattern hit syrupUSDC, wstETH, rETH, cbETH, WBTC, WETH/USDC, sDAI the same day.

`bucketTake`, `take`, `removeCollateral`, and `repayDebt` are all plain public functions. The `validate(...)` staticcall seen in the live tx is the attacker contract's own `tx.origin` check, not an Ajna gate.

---

## Background

Ajna v2 is a peer-to-pool lending protocol: each pool is one collateral / one quote pair, with lenders depositing quote into price-indexed **buckets** (a Fenwick tree) and borrowers drawing against their collateral. There is **no governance, no pause, no external price feed**. Liquidations are Dutch auctions whose start price and `bucketTake` settlement price are functions of pool-internal state.

That architecture is a feature for censorship resistance. It is a bug when one actor can:

1. Open an over-leveraged borrower and get it kicked into auction.
2. Sit as a lender in a chosen bucket.
3. `bucketTake` itself at that bucket's price, converting most of the debt into bucket LP (collateral claim) while leaving a dust remainder.
4. Settle the auction with a tiny `take`, then as the borrower pull the now-unencumbered collateral.

The loss lands on the pool's *other* lenders: they still see a "repaid" loan, but the collateral that should have covered it has left.

Campaign breakdown (same bug class, seven pools):

| Pool | Reported loss |
|---|---:|
| syrupUSDC | $173.7K |
| wstETH | $159.8K |
| rETH | $127.4K + $15.6K |
| **cbETH (this PoC)** | **$124.8K + $12.1K** |
| WBTC | $101.8K |
| WETH/USDC | $42.0K |
| sDAI | $18.0K |
| **Total** | **~$775K** |

---

## The vulnerable code

Ajna's pool impl is verified; the economic bug is in **who is allowed to compose** `bucketTake` / `take` / `repayDebt`, not a missing `onlyOwner`. Reconstructing the public surface the PoC actually calls ([test/AjnaFinance_exp.sol](test/AjnaFinance_exp.sol)):

```solidity
interface IAjnaPool {
    function bucketTake(address borrower, bool depositTake, uint256 index) external;
    function removeCollateral(uint256 maxAmount, uint256 index) external returns (uint256, uint256);
    function take(address borrower, uint256 maxAmount, address callee, bytes calldata data) external;
    function repayDebt(
        address borrower,
        uint256 maxQuoteTokenAmountToRepay,
        uint256 collateralAmountToPull,
        address collateralReceiver,
        uint256 limitIndex
    ) external;
}
```

`bucketTake(borrower, depositTake=false, index=2000)` consumes the bucket's quote deposit to repay the auctioned debt at the **bucket's** price and awards the taker bucket LP. There is no check that the taker is independent of the borrower, no external price bound, and no minimum quote-in / collateral-out ratio against a feed.

`repayDebt` after the auction is settled (`kickTime == 0`) lets the **borrower** pull remaining collateral to an arbitrary `collateralReceiver`. Combined with a self-take that already cleared the debt at a sweetheart price, that pull is the drain.

---

## Root cause

Three design choices compose into a critical:

1. **No external price.** Bucket 2000's price is whatever the attacker arranged in earlier setup txs (already sitting at the fork). Nothing can say "this collateral is worth ~1:1 with WETH, you cannot settle 48 cbETH for 3.5 WETH."
2. **No identity separation.** The protocol cannot tell that the borrower, the bucket depositor, and the taker are the same economic actor. Self-dealing is in-protocol.
3. **Auction settlement frees the rest.** After `take` clears the residual 3.47 WETH, `repayDebt(borrower, 0, collateral, taker, idx)` is a legitimate "I repaid, give me my collateral" path — except the collateral was never paid for at a fair price.

The live attacker funded the residual `take` through a Balancer flash loan plus a cbETH→WETH swap. That financing is economically neutral; the PoC `deal`s 100 WETH as working capital and asserts the same net value.

---

## Preconditions

- A borrower position already in an **active auction** (here: debt 49.36 WETH, collateral 48.13 cbETH, `kickTime != 0`).
- A Fenwick bucket the attacker owns with enough quote to `bucketTake` most of that debt (bucket 2000 ≈ 49.34 WETH).
- Working capital for the residual `take` (~3.5 WETH; flash-loanable).
- Ability to `prank` / actually control the borrower for the final `repayDebt`. In the live campaign the attacker deployed and funded that borrower in earlier txs.

---

## Attack walkthrough (numbers from [output.txt](output.txt))

Standing state at block 25,854,887:

| Item | Value |
|---|---:|
| Borrower debt | 49.36 WETH |
| Borrower collateral | 48.13 cbETH |
| Bucket 2000 quote | ~49.34 WETH (attacker) |

| # | Step | Effect |
|---|---|---|
| 1 | `bucketTake(borrower, false, 2000)` | Bucket quote repays debt 49.36 → **3.47 WETH**; taker is awarded bucket LP. |
| 2 | `removeCollateral(max, 2000)` | First cbETH slice pulled from the bucket LP. |
| 3 | `take(borrower, max, taker, "")` | Residual 3.47 WETH cleared; auction settles (`kickTime == 0`). |
| 4 | `prank(borrower); repayDebt(borrower, 0, freedCollateral, taker, 7388)` | Remaining ~46.5 cbETH sent to the taker. |

PoC result:

```
taker cbETH gained: 48.127374524782937205
taker WETH spent:    3.474032191998137190
net ETH-equivalent drained: 44.653342332784800015
[PASS] testExploit()
```

On-chain the same value was split as ~43.75 cbETH + ~1.5 WETH net because of the flash-loan + swap path. Net ETH-eq matches.

---

## Diagrams

### Sequence

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant T as Taker contract
    participant P as Ajna ERC20Pool
    participant B as Attacker borrower

    Note over P: Auction live<br/>debt 49.36 WETH / coll 48.13 cbETH<br/>bucket 2000 holds attacker quote

    A->>T: bucketTakeLeg(borrower)
    T->>P: bucketTake(borrower, false, 2000)
    Note over P: debt 49.36 to 3.47 WETH<br/>taker awarded bucket LP
    T->>P: removeCollateral(max, 2000)
    P-->>T: cbETH from bucket LP

    A->>T: settleLeg(borrower)
    T->>P: take(borrower, max, taker, empty)
    Note over P: residual debt cleared<br/>kickTime = 0

    A->>B: prank as borrower
    B->>P: repayDebt(borrower, 0, freedColl, taker, 7388)
    P-->>T: remaining ~46.5 cbETH

    Note over T: 48.13 cbETH in, 3.47 WETH out<br/>net +44.65 ETH-eq
```

### Why self-dealing beats an oracle-free pool

```mermaid
flowchart TD
    S0["Attacker owns borrower in auction<br/>and the quote sitting in bucket 2000"]
    S1["bucketTake at the bucket price<br/>debt mostly repaid from own deposit"]
    S2["removeCollateral pulls awarded cbETH"]
    S3["take settles residual 3.47 WETH"]
    S4["repayDebt as borrower<br/>sends freed collateral to taker"]
    S5["Pool lenders eat the gap:<br/>48.13 cbETH gone, ~3.47 WETH in"]

    S0 --> S1 --> S2 --> S3 --> S4 --> S5
    style S1 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S5 fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Bound `bucketTake` / `take` against an independent price.** Even an oracle-free protocol can refuse a take whose implied collateral/quote ratio is outside a TWAP or a slow-moving internal EMA by more than X%.
2. **Separate identities.** Disallow the borrower (or an address it authorizes) from being the taker on its own auction; or require the taker to post quote that did not originate from the same bucket the borrower just interacted with in-tx.
3. **Haircut self-takes.** If `msg.sender` of `bucketTake` is the borrower or a known affiliate, settle at a penal price, not at the bucket's posted price.
4. **Don't free leftover collateral to the underwater borrower after a sweetheart take.** Residual collateral after a take that repaid less than a fair value of the seized collateral should stay in the pool (or go to lenders), not `repayDebt` out.
5. **Pause / migration path.** Ajna v2 has no governance pause; users had to withdraw themselves. A next version needs an emergency switch or immutable but bounded take math.

---

## Fix

**Refuse bucket takes from buckets priced above the auction's neutral price.** `bucketTake()` in the
pool implementation (`ERC20Pool`, `0x05bB4F63…21`) now reads the neutral price stored when the loan
was kicked and reverts with a new `BucketPriceGtNeutralPrice()` error if the chosen bucket is priced
above it. Nothing else changes: same storage layout, same external interface, same linked
libraries; `take()`, `repayDebt()` and the auction math are untouched.

```diff
 import {
     _getCollateralDustPricePrecisionAdjustment,
+    _priceAt,
     _roundToScale,
     _roundUpToScale
 }                                               from './libraries/helpers/PoolHelper.sol';
 ...
+    /// @notice The bucket's price is above the neutral price of the auction it would take.
+    error BucketPriceGtNeutralPrice();
+
 ...
     ) external override nonReentrant {
 
         PoolState memory poolState = _accruePoolInterest();
+
+        // The bucket's lenders pay the bucket price for the collateral: directly in a deposit take,
+        // and through the taker's LP reward (bucket price - auction price) in an arb take.
+        // Never let a bucket priced above the auction's neutral price repay the auctioned debt.
+        uint256 neutralPrice = auctions.liquidations[borrowerAddress_].neutralPrice;
+        if (neutralPrice != 0 && _priceAt(index_) > neutralPrice) revert BucketPriceGtNeutralPrice();
 
         TakeResult memory result = TakerActions.bucketTake(
```

**Why it stops the exploit.** The drain is the first leg. Just over an hour after the kick (the
take cooldown) the auction price is still ~32 × the reference price, ~32.7 WETH per cbETH, and `bucketTake(borrower, false, 2000)`
spends bucket 2000's whole 49.34 WETH deposit on 1.51 cbETH of collateral. Bucket 2000 sits at
index 2000, ~46,777 WETH per cbETH, and an arb take pays the taker LP worth
(bucket price − auction price) × collateral, so the taker redeems the full 1.51 cbETH and the
bucket's lenders are left with almost nothing: they effectively bought collateral at the bucket
price. With the debt mostly repaid that way, a 3.47 WETH `take()` settles the auction and the
borrower pulls back its remaining 46.51 cbETH. The neutral price of this auction is 1.0268 WETH per
cbETH (the price above which Ajna already penalizes the kicker), so the patched pool refuses
bucket 2000 in both the arb-take and the deposit-take form. The rest of the script then fails on
its own: the settling `take()` now has to pay the whole 52.82 WETH of debt (including the 7% take
penalty) from the taker's WETH, and `repayDebt()` cannot pull collateral from a loan still in
auction (`AuctionActive()`). Bucket 2000 keeps its 49.34 WETH and the 48.13 cbETH stay pledged. A
plain `take()` above the neutral price is still allowed: it spends the taker's own WETH, not lender
deposits.

**Provenance.** Derived; no code fix to adopt was found. Ajna pools are immutable and have no
governance or pause, the `ajna-core` repository has no commit after February 2024, and the current
`TakerActions._takeBucket` on `master` still only checks that the auction price does not exceed the
bucket price. The Ajna post linked below could not be read. Our fix implements remediation item 1
above with the pool's own reference instead of an external feed: lender deposits may be used to buy
auctioned collateral only at or below the auction's neutral price. It sits in `ERC20Pool.bucketTake`
because the bucket-take logic itself lives in the separately deployed `TakerActions` library. The
fork state does not say who owns bucket 2000's LP; what the trace does show is that bucket 2000's
deposit, not the taker's WETH, repaid 49.34 WETH of the 52.82 WETH debt (49.36 WETH plus the 7%
take penalty).

**Verified with Foundry.** The patched source ([patch/src/src/ERC20Pool.sol](patch/src/src/ERC20Pool.sol))
is compiled with the on-chain implementation's exact compiler settings and library addresses
(the bytecode of the unpatched source matches the deployed code), and etched over the pool's
implementation at the fork block ([patch/runtime/](patch/runtime/0x05bb4f6362b02f17c1a3f2b047a8b23368269a21.hex)).
[test/AjnaFinance_patch.sol](test/AjnaFinance_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2026-08-AjnaFinance_exp --match-path test/AjnaFinance_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_selfTakeDrainsCollateral` (control, original code) | PASS: bucket 2000 spends 49.34 WETH; the taker ends with 48.127 cbETH for 3.474 WETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `bucketTake` reverts with `BucketPriceGtNeutralPrice()` (arb and deposit take); `take` and `repayDebt` revert; bucket 2000 keeps 49.34 WETH, the borrower keeps 48.13 cbETH pledged, the taker gets 0 cbETH |
| `test_patched_bucketTakeBelowNeutralPriceStillWorks` (liquidation still works) | PASS: 6.5 h after the kick a keeper arb-takes into a bucket at 0.980 WETH/cbETH: it buys all 48.13 cbETH for 34.59 WETH of deposit and earns 12.23 LP; lenders' cost 0.973 WETH per cbETH. A bucket at 1.030 (above the neutral price) is refused |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" jumps to the new check in `bucketTake()`,
where the first leg reverts before any deposit moves.

---

## How to reproduce

```bash
_shared/run_poc.sh 2026-08-AjnaFinance_exp --mt testExploit -vvvvv
```

Expected tail:

```
taker cbETH gained: 48.127374524782937205
net ETH-equivalent drained: 44.653342332784800015
[PASS] testExploit()
```

---

*Reference: https://x.com/ajnafi/status/2093730105713377452*
