# SKC — a bare transfer to the pair is a sale, and the next sale can remove 100% of the pair's SKC reserve

> **Vulnerability classes:** vuln/defi/reserve-manipulation · vuln/logic/transfer-counted-as-sale · vuln/access-control/permissionless-reserve-removal
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 140,046,764 and `[PASS] testExploit` plus `[PASS] testControl_BenignRoundTripNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **~110.97 WBNB (~48.1K USD)** drained from the SKC/WBNB pair; the attacker netted **38.497687025941666340 WBNB** on-chain. The offline PoC replays the sequence without the one third-party SKC sale that landed between the attacker's transactions, so it nets **37.826264225630315797 WBNB**; the pair's WBNB reserve is emptied from 112.49 WBNB to 1 wei in both. |
| **Vulnerable contract** | SKCToken ("Spark") [`0x0AA30a33538b057c5129c2ed3f837e7774b72739`](https://bscscan.com/address/0x0aa30a33538b057c5129c2ed3f837e7774b72739#code) |
| **Victim** | SKC/WBNB PancakeSwap V2 pair [`0x624F2F764fDF7F1F97FA17B86dBe0BA4Dc01E97D`](https://bscscan.com/address/0x624f2f764fdf7f1f97fa17b86dbe0ba4dc01e97d) (token0 = SKC) and its LP holders |
| **Attack tx** | [`0xbd54cb5bd88beca5ab0abb056b0db60c7d3faf2ae238181be2e6d95eb38fbf2c`](https://bscscan.com/tx/0xbd54cb5bd88beca5ab0abb056b0db60c7d3faf2ae238181be2e6d95eb38fbf2c) (prep in blocks 140,046,765 and 140,046,775) |
| **Chain / block / date** | BNB Chain / fork block **140,046,764** (one block before the prep tx) / 2026-12-18 |

## TL;DR

`SKCToken._transfer` treats any transfer whose recipient is the pair as a **Sell**, even when no swap happens. Before booking the sale it runs `_processPreviousRemoval`, which takes `pendingRemovalGross` — the running total of earlier sale amounts — and physically moves SKC **out of the pair** to the dead address and the incentive pool, then calls `pair.sync()`. The amount it can move in one shot is capped at `base * maxRemovalBps / 10000`, and `maxRemovalBps` was configured to **10000** (100%). So a single sale can wipe essentially the whole SKC reserve of the pair, provided `pendingRemovalGross` is large enough. The sale then adds its own amount to `pendingRemovalGross`.

Because a bare `transfer(pair, amount)` counts as a sale, anyone can inflate `pendingRemovalGross` for free by shovelling SKC into the pair. Two per-block guards slow this down — a seller may not sell in a block in which it received SKC (`lastReceivedBlock[from] != block.number`), and the `SettlementReceiver` caps each seller at $10k of sales per block — so the attacker spreads the work over helper contracts that are funded one block and sell the next. This makes the attack **inherently span two blocks**.

The sequence: in block 140,046,765 the attacker buys SKC and hands 430.4M SKC to each of six helper contracts (plus 20,000 SKC to a seventh "trigger"). In block 140,046,775 the six helpers each send their SKC to the pair, pushing `pendingRemovalGross` to ~2.58B SKC. The attacker then buys 373.14M SKC fifteen times (six with its own WBNB, nine funded by a 206,170 WBNB no-fee flash loan from Lista DAO Moolah), and finally the trigger sells 10,000 SKC: `_processPreviousRemoval` fires on that 2.58B gross, removes the pair's SKC down to ~1 wei and syncs, and the 10,000 SKC sold in are now enough to swap out the pair's entire WBNB reserve.

Reproduction: the attacker starts with 200 WBNB of its own capital and walks away with **+37.826264 WBNB**. The negative control runs the same buy-then-sell round trip across the same two blocks but **without** the six helper sells that inflate `pendingRemovalGross`; it only pays the SKC trade taxes and the swap fee and **loses 0.8587 WBNB**, isolating the helper-driven reserve removal as the sole source of the gain.

## The call

```solidity
function _processPreviousRemoval(TaxRules.Tier tier) private {
    uint256 gross = pendingRemovalGross;
    if (gross == 0 || !cachedPriceHealthy) return;
    (uint256 base, uint256 quote) = _settlementReserves();
    if (!_pairIsSynced(base, quote)) return;
    bool stopped = burnPermanentlyStopped || totalSupply.sub(balanceOf[DEAD]) <= CIRCULATING_FLOOR;
    (uint256 processed, uint256 burn, uint256 reward) =
        TaxRules.cappedRemoval(gross, tier, base, stopped, base.mul(maxRemovalBps).div(10_000)); // @> cap = 100% of the pair's SKC
    pendingRemovalGross = gross.sub(processed);
    if (burn != 0) _move(pair, DEAD, burn);        // @> SKC leaves the pair
    if (reward != 0) _move(pair, incentivePool, reward);
    if (burn != 0 || reward != 0) {
        ISettlementPair(pair).sync();              // @> reserves now reflect the removal
        ...
    }
}
```

And the branch in `_transfer` that makes a plain transfer-in count as a sale and grow the removable gross:

```solidity
if (kind == TransferKind.Sell && from != pair) {
    _processPreviousRemoval(tier);
    pendingRemovalGross = pendingRemovalGross.add(amount);   // @> any transfer to the pair accumulates removable gross
}
```

With `maxRemovalBps = 10000` the per-call cap is `base * 10000 / 10000 = base`, i.e. the entire SKC reserve of the pair. A gross built cheaply from six transfers-in is then released in one sale, leaving the pair with ~1 wei of SKC while its WBNB is untouched — exactly the imbalance an AMM pays out on.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant H as Helpers
    participant M as Moolah
    participant T as SKCToken
    participant P as Pair
    A->>P: block one buy SKC and fund six helpers
    A->>H: give each helper 430M SKC
    H->>P: next block helpers send SKC to pair growing gross
    A->>M: flash borrow 206170 WBNB no fee
    A->>P: buy SKC fifteen times
    A->>P: trigger sells 10000 SKC
    P->>T: processPreviousRemoval wipes the pair SKC reserve
    A->>P: swap out all of the pair WBNB
    A->>M: repay flash loan
```

## Fix

**Never let one sale remove more than a small slice of the pair's SKC reserve.** The drain needs a single removal to take essentially 100% of the pair's SKC; the deployed `maxRemovalBps = 10000` is exactly what allows that. Clamp the per-call removal at the vulnerable site to a hard fraction of the current reserve (here 1%), independent of the configured `maxRemovalBps`, so a cheaply-accumulated `pendingRemovalGross` can no longer wipe the reserve in one transaction:

```diff
 function _processPreviousRemoval(TaxRules.Tier tier) private {
     uint256 gross = pendingRemovalGross;
     if (gross == 0 || !cachedPriceHealthy) return;
     (uint256 base, uint256 quote) = _settlementReserves();
     if (!_pairIsSynced(base, quote)) return;
     bool stopped = burnPermanentlyStopped || totalSupply.sub(balanceOf[DEAD]) <= CIRCULATING_FLOOR;
+    // One sale may remove at most 1% of the pair's SKC reserve, so a pendingRemovalGross
+    // accumulated from bare transfers-in cannot empty the reserve in a single transaction.
+    uint256 cap = base.mul(maxRemovalBps).div(10_000);
+    uint256 hardCap = base / 100;
+    if (cap > hardCap) cap = hardCap;
     (uint256 processed, uint256 burn, uint256 reward) =
-        TaxRules.cappedRemoval(gross, tier, base, stopped, base.mul(maxRemovalBps).div(10_000));
+        TaxRules.cappedRemoval(gross, tier, base, stopped, cap);
     pendingRemovalGross = gross.sub(processed);
     if (burn != 0) _move(pair, DEAD, burn);
     if (reward != 0) _move(pair, incentivePool, reward);
     ...
 }
```

**Why it stops the exploit.** The attacker's final trigger sells only 10,000 SKC; the whole drain depends on `_processPreviousRemoval` emptying the pair first. With the removal clamped to 1% of the reserve, the trigger sale leaves ≥99% of the pair's SKC in place, so the 10,000-SKC input can no longer swap out the pair's WBNB — the round trip collapses to a large buy and a tiny sale that nets a loss, exactly like the negative-control test. An equivalent, even smaller change is to reject `maxRemovalBps_` above a few hundred bps in `configureModules` (`require(maxRemovalBps_ <= 100, ...)`), but that only helps a fresh deployment; the clamp above also fixes a contract already configured with `maxRemovalBps = 10000`. The deeper design smell — counting a bare `transfer(pair, …)` as a realized sale that accumulates removable gross with no swap — should additionally be addressed by only booking removal gross against SKC that actually traded through `pair.swap`.

> **Provenance.** The incident was reported by [@exvulsec](https://x.com/exvulsec/status/2133888093392683341). The SKCToken source is verified on BscScan; no fixed redeploy was found, so the Solidity above is the recommended patch, not something the project is known to have shipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-SKC_exp -vv
```

`testExploit` runs the two-block attack and asserts the attacker ends above its 200 WBNB of starting capital (measured net +37.826264225630315797 WBNB) while the pair's WBNB reserve is drained to 1 wei. `testControl_BenignRoundTripNoProfit` runs the same buy-and-sell round trip across the same two blocks **without** the six helper sells that inflate `pendingRemovalGross`, and asserts it loses money — isolating the reserve removal as the sole source of profit.
