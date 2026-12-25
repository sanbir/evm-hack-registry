# Meshswap — a leveraged-LP health check trusts a price oracle frozen since 2025-07-01

> **Vulnerability classes:** vuln/oracle/stale-price · vuln/oracle/no-staleness-check · vuln/defi/collateral-overvaluation
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Polygon at block 99,128,161 and `[PASS] testExploit` plus `[PASS] testControl_NoLeverageNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | The reproduced transaction drains the WETH SinglePool's remaining cash: **11.03 WETH** (11.031494 → 0.001494), netting the attacker **1.189896647677290480 WETH**. Across both attack txs the pool lent 13.03 WETH against LP worth less than the debt and the attacker netted ~1.4345 WETH (~$2K). The seedless Playground nets the same 1.189896 WETH. |
| **Vulnerable contract** | Meshswap leveraged WMATIC/WETH LP [`0xE5f58007b15cFBC03BE9B3A789c1903772a6F467`](https://polygonscan.com/address/0xe5f58007b15cfbc03be9b3a789c1903772a6f467) (`openPositionToken`), reading the stale price oracle [`0x036bcd70fba687969934c1014e5919fed2f7e977`](https://polygonscan.com/address/0x036bcd70fba687969934c1014e5919fed2f7e977) |
| **Victim** | Meshswap WETH SinglePool [`0x865824C7ddF5a7486fe048bbBa2425D9c1F4903D`](https://polygonscan.com/address/0x865824c7ddf5a7486fe048bbba2425d9c1f4903d) (the lenders) |
| **Attack tx** | [`0x7768fb4c5398a9c8fc0e3010e434d06b36e52cacb2f073eae2e4dae9f2030e0d`](https://polygonscan.com/tx/0x7768fb4c5398a9c8fc0e3010e434d06b36e52cacb2f073eae2e4dae9f2030e0d) (tx 2; tx 1 is `0x34bcd8d6…`) |
| **Chain / block / date** | Polygon / fork block **99,128,161** (one block before tx 2) / 2026-12-16 |

## TL;DR

Meshswap's leveraged LP lets a user deposit WMATIC and WETH, borrow more from the single-asset lending pools, and have the contract turn everything into WMATIC/WETH LP; it then checks that the position is healthy before accepting the loan. The health check values the LP with a protocol price oracle whose WMATIC and WETH prices are **stored values last written on 2025-07-01**: WMATIC 0.1873 USD and WETH 2,483.73 USD, while Chainlink at the attack block reads 0.0576 and 1,406.44.

LP is priced as `2 * sqrt(reserve0 * reserve1 * price0 * price1) / supply`, so the stale prices overvalue the LP collateral by `sqrt(3.25 * 1.77) = 2.40x` while overvaluing the WETH debt only `1.77x`. The gap means the health check accepts a position whose LP is really worth **less than its WETH debt**.

The attacker flash-borrows WMATIC and WETH from Balancer, calls `openPositionToken` with a WETH-heavy mix and a 11.03 WETH borrow, which leaves the tiny WMATIC/WETH pair far from market price, then sells the surplus WMATIC back into that pair to pull the WETH out. Its own deposit comes back through the trade, and the difference between the borrowed WETH and the real value of the abandoned LP is the profit. Nothing liquidates the position because the stale oracle still rates it healthy. Over the two attack txs the WETH lending pool's cash fell from 13.03 to 0.0015 WETH.

Reproduction: one flash-loaned round trip drains the pool's remaining **11.03 WETH** and keeps **1.189896 WETH**. A benign control that runs the same flash-loan capital and pair swaps but *without* the `openPositionToken` borrow only pays fees and *loses* ~3.97 WETH — so the stale-oracle-backed borrow is the entire source of the gain.

## The call

```solidity
// Meshswap leveraged LP, openPositionToken(...): the position's collateral is valued with the
// protocol oracle before the borrow is granted (implementation unverified; reconstructed from traces):
function openPositionToken(uint amount0, uint amount1, uint borrow0, uint borrow1, uint minLp) external {
    // ... pull deposits, borrow from the single-asset pools, swap surplus, mint LP into the pair ...
    uint lpValue  = oracle.lpPrice(pair);            // @> 2*sqrt(r0*r1*p0*p1)/supply, p0/p1 are STALE (2025-07-01)
    uint debtValue = oracle.getPrice(WETH) * debt;   // @> WETH price also STALE, but only 1.77x off
    require(lpValue >= debtValue * MIN_RATIO / 1e18, "unhealthy");  // passes: LP overvalued 2.40x
}
```

Because `oracle.getPrice` returns a value that was written months before and is never re-checked for freshness, `lpValue` is inflated 2.40x and the loan against an under-water position is approved. The position is then abandoned; the same stale read keeps any liquidator away.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant B as Balancer
    participant L as LeveragedLP
    participant O as StaleOracle
    participant S as Lender
    participant P as Pair
    A->>B: flash loan WMATIC and WETH
    A->>L: openPositionToken deposit and borrow WETH
    L->>O: value the LP collateral
    O-->>L: stale price rates the position healthy
    L->>S: lend 11 WETH against overvalued LP
    A->>P: sell surplus WMATIC and pull WETH out
    A->>B: repay flash loans and keep surplus WETH
```

## Fix

**Reject a price the oracle has not refreshed recently (or read a live feed), so a frozen price can never value collateral.** The one-point change is to make the oracle's price getter enforce a maximum age on its stored value instead of returning it unconditionally. Any read older than the bound reverts, which halts `openPositionToken`'s health check rather than letting it accept an overvalued position.

```diff
 function getPrice(address token) public view returns (uint256) {
-    return storedPrice[token];
+    PriceData memory p = storedPrice[token];
+    require(block.timestamp - p.updatedAt <= MAX_PRICE_AGE, "stale price");
+    return p.price;
 }
```

**Why it stops the exploit.** The attack depends on the LP being valued with prices frozen at 2025-07-01 — roughly 18 months stale at the attack block. With a `MAX_PRICE_AGE` on the order of an hour, every `getPrice` the health check calls reverts, so `openPositionToken` cannot mint a loan against the LP at all until the prices are updated. Once prices are refreshed to market, `lpValue` tracks the LP's real worth (~1.77x like the debt rather than 2.40x), the position is no longer over-collateralized on paper, and the under-water borrow is rejected — exactly the no-profit outcome of the negative-control test. An equivalent fix is to value collateral from a live Chainlink feed (`latestRoundData` with its own `updatedAt`/`answeredInRound` staleness guard) instead of a manually-pushed stored price; the staleness bound above is the smaller change.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133222602755957032). The leveraged-LP implementation (`0x01ab97a2…`) and the price oracle are unverified on PolygonScan, so the health-check and oracle Solidity above are reconstructed from traces and fork runs and the diff is the recommended patch, not something the project is known to have shipped. No etched-bytecode patch tier is provided because the source is unverified.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-Meshswap_exp -vv
```

`testExploit` replays attack tx 2 and asserts the attacker nets exactly 1,189,896,647,677,290,480 wei WETH while the WETH lending pool's cash drops from 11.03 to 0.0015 WETH. `testControl_NoLeverageNoProfit` runs the same flash-loan capital and pair swaps without the `openPositionToken` borrow and asserts it loses money, isolating the stale-oracle-backed leveraged borrow as the sole source of profit.
