# NLX Oracle: multiple in-block price fetches enable risk-free arbitrage

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/50882-multiple-price-fetches-leading-to-arbitrage-in-oracle-implem.md -->

**Protocol:** NLX (a fork of GMX-synthetics) · **Auditor:** Halborn · **Severity:** High
**AuditVault:** [#50882](https://github.com/Auditware/AuditVault/blob/main/findings/50882-multiple-price-fetches-leading-to-arbitrage-in-oracle-implem.md) · **Report:** <https://www.halborn.com/audits/coredao/nlx>
**Vulnerable source:** `src/nlx/contracts/oracle/Oracle.sol` — `_setPricesFromPriceFeeds` (L321-L362) / `_getPriceFeedPrice` (L283-L313)
**Fix commit:** [nlx-synthetics `a2f22a0`](https://github.com/NLX-Protocol/nlx-synthetics/commit/a2f22a08fa824131d9f88fdff1e23684ad84b0db) · **Family:** [gmx-io/gmx-synthetics](https://github.com/gmx-io/gmx-synthetics)

## Root cause

`Oracle.setPrices()` is the keeper entrypoint that prices every protocol action. It calls
`_setPricesFromPriceFeeds`, which:

```solidity
// Oracle.sol L321-L330 (unmodified, vendored under src/nlx/)
function _setPricesFromPriceFeeds(..., bytes[] memory pythUpdateData) internal {
    uint updateFee = pyth.getUpdateFee(pythUpdateData);
    require(updateFee <= msg.value, "not enough funds to update price feeds");
    pyth.updatePriceFeeds{value: updateFee}(pythUpdateData);   // caller supplies the update blob
    for (uint256 i; i < tokens.length; i++) {
        (bool hasPriceFeed, uint256 price) = _getPriceFeedPrice(dataStore, token); // reads pyth.getPrice
        ...
        _setPrimaryPrice(token, priceProps);
    }
}
```

The caller supplies `pythUpdateData` and the oracle applies **whichever** price that blob decodes to,
with the only freshness check being a coarse `heartbeatDuration` (1 day). Pyth publishes a new signed
price roughly every 400ms, so at any moment there are **several valid, signed prices** for the same feed.
Nothing pins the price used within a block to a single reference. A keeper (or anyone who controls order
execution ordering) can therefore run `setPrices → action → clearAllPrices → setPrices → action` inside a
**single transaction** and settle two actions at **two different valid prices** — a risk-free arbitrage /
backrun against the other side of the trade.

The reported on-chain evidence ([basescan `0x0e0c22…b51b95`](https://basescan.org/tx/0x0e0c22e5996ae58bbff806eba6d51e8fc773a3598ef0e0a359432e08f0b51b95))
shows exactly this: within one tx, `updatePriceFeeds` was invoked twice and two distinct prices were read —
`226646416525` (publishTime `1706358779`) and `226649088828` (publishTime `1706358790`).

## What the PoC does (real audited code, local deploy)

The PoC deploys the **real, unmodified** NLX `Oracle` plus its real dependency graph (`RoleStore`,
`DataStore`, `EventEmitter`, `OracleStore`, `Keys`, `Precision`, `Price`) — no stubbing of the vulnerable
consumer. The only non-audited pieces are (1) a minimal, honest `ControlledPyth` implementing the real
`IPyth` interface (`updatePriceFeeds` records whatever price the signed blob carries; `getPrice` returns it —
signature verification is external to the bug), and (2) a minimal `MiniERC20` + a thin `CashSettledLong`
venue that settles both legs off `oracle.getPrimaryPrice`, exactly as a GMX-style market does.

Numbers (with `priceFeedMultiplier = 1e30`, so `adjustedPrice == raw pyth price`):

| Step | Call | Recorded primary price |
|------|------|------------------------|
| Leg 1 | `oracle.setPrices(pythBlob_A)` → `openLong(size)` | `226,646,416,525` |
| — | `oracle.clearAllPrices()` | — |
| Leg 2 (same tx) | `oracle.setPrices(pythBlob_B)` → `closeLong()` | `226,649,088,828` |

Both legs execute in **one transaction**. The venue pays the long
`size * (B − A) = 1,000,000 * (226,649,088,828 − 226,646,416,525) = 2,672,303,000,000` USD out of the LP
reserve — for zero risk. If the oracle had returned a single consistent per-block price, entry == exit and
the profit would be **0**, so the harm is produced entirely by the oracle bug.

**Asserted harm:** attacker USD balance `+2,672,303,000,000`; LP reserve `−2,672,303,000,000`; and the same
token recorded two distinct primary prices in one tx (`226,646,416,525 != 226,649,088,828`).

```mermaid
sequenceDiagram
    actor K as Keeper / attacker
    participant O as NLX Oracle (real)
    participant P as Pyth feed
    participant V as CashSettledLong (LP)
    K->>O: setPrices(pythBlob_A)  [valid @ t]
    O->>P: updatePriceFeeds(A) #59; getPrice()
    O-->>K: primaryPrice = 226,646,416,525
    K->>V: openLong(size)  @ price A
    K->>O: clearAllPrices()
    Note over K,O: same transaction
    K->>O: setPrices(pythBlob_B)  [valid @ t+11s]
    O->>P: updatePriceFeeds(B) #59; getPrice()
    O-->>K: primaryPrice = 226,649,088,828
    K->>V: closeLong()  @ price B
    V-->>K: pay size*(B-A) = 2,672,303,000,000 USD
```

## Reproduce

```bash
_shared/run-poc/run_poc.sh 50882-multiple-price-fetches-leading-to-arbitrage-in-oracle-implem_exp -vvvvv
```

Expected: `[PASS] test_multi_fetch_arbitrage_drains_counterparty`.

## Fix

**Cache the first Pyth price fetched for a token in each block.** `_getPriceFeedPrice` stores the Pyth print on the first read of a token in a block and returns that cached print on later reads in the same block. The two new mappings are appended after `primaryPrices`; `setPrices`, `clearAllPrices`, and `getPrimaryPrice` keep the same signatures. This is the fix NLX shipped ([commit a2f22a0](https://github.com/NLX-Protocol/nlx-synthetics/commit/a2f22a08fa824131d9f88fdff1e23684ad84b0db)).

```diff
     mapping(address => Price.Props) public primaryPrices;
+    mapping(address => uint256) public lastPriceUpdateBlock;
+    mapping(address => PythStructs.Price) public blockPriceCache;
 
-    function _getPriceFeedPrice(DataStore dataStore, address token) internal view returns (bool, uint256) {
+    function _getPriceFeedPrice(DataStore dataStore, address token) internal returns (bool, uint256) {
         bytes32 priceFeedId = dataStore.getBytes32(Keys.priceFeedIdKey(token));
 
         if (priceFeedId == bytes32(0)) {
             return (false, 0);
         }
 
-        PythStructs.Price memory currentPrice = pyth.getPrice(priceFeedId);
+        PythStructs.Price memory currentPrice;
+
+        // Stamp block.number + 1 so an unset mapping (0) is not treated as a hit
+        // when the chain's current block is 0. Same per-block cache NLX shipped.
+        if (lastPriceUpdateBlock[token] == block.number + 1) {
+            currentPrice = blockPriceCache[token];
+        } else {
+            currentPrice = pyth.getPrice(priceFeedId);
+            blockPriceCache[token] = currentPrice;
+            lastPriceUpdateBlock[token] = block.number + 1;
+        }
+
         uint256 timestamp = currentPrice.publishTime;
```

**Why it stops the exploit.** Leg 1 still records 226,646,416,525 and caches that print. Leg 2 still submits the later blob 226,649,088,828, but the second `setPrices` reuses the cached first print. `closeLong` then sees exit == entry, pays 0, and `run()` reverts on `require(pxB == PRICE_B, "leg2 price")`. The LP reserve stays 1e24 USD and the attacker USD balance stays 0.

**Provenance.** Halborn recommended bounding in-block price deviation. NLX shipped a per-block cache instead (`lastPriceUpdateBlock` / `blockPriceCache`). The shipped test is `lastPriceUpdateBlock[token] == block.number`. This Playground records block 0, and an unset mapping is also 0, so that verbatim check treats the first fetch as a cache hit and returns price 0. The patch stores `block.number + 1` so 0 means unset; the cache behavior is otherwise the shipped one. The same commit also refunds unused Pyth update ETH; that refund is unrelated and is not included. The earlier short Fix paragraph in this write-up described a deviation threshold and named CoreDAO; the shipped change is the cache above. The patched copies re-point relative imports so they compile from `patch/src`; those lines change no logic.

**Verified with Foundry.** The patched Oracle is [patch/src/src/nlx/contracts/oracle/Oracle.sol](patch/src/src/nlx/contracts/oracle/Oracle.sol); the Playground exploit copy that deploys it is [patch/src/test/50882-multiple-price-fetches-leading-to-arbitrage-in-oracle-implem.sol](patch/src/test/50882-multiple-price-fetches-leading-to-arbitrage-in-oracle-implem.sol); [test/50882-multiple-price-fetches-leading-to-arbitrage-in-oracle-implem_patch.sol](test/50882-multiple-price-fetches-leading-to-arbitrage-in-oracle-implem_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_multi_fetch_arbitrage_drains_counterparty` (control, original code) | PASS: two in-block prices, attacker USD +2,672,303,000,000, LP reserve down by the same amount |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `leg2 price`; LP reserve stays 1e24 USD, attacker USD 0 |
| `test_patched_sameBlockCacheAndLaterBlockStillWork` (functionality) | PASS: same-block refetch keeps A, a flat open/close pays 0, the next block records B |
| `test_patched_firstFetchWorksAtBlockZero` (functionality) | PASS: the first fetch at block 0 records A |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Oracle. "Go to the fix" stops on the second `setPrices` call, which now records the cached first price.
