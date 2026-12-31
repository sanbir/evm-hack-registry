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

**Take SKC out of the pair at most once per block, and at most 1% of its reserve each time.** `_processPreviousRemoval` still settles the removal owed for earlier sales, but two limits now hold whatever `maxRemovalBps` is set to (it is 10000 on chain): a removal takes at most 1% of the pair's SKC reserve (`REMOVAL_CAP_BPS = 100`), and only one removal runs per block (`_lastRemovalBlock`). Gross that does not fit stays in `pendingRemovalGross` for later blocks. One storage slot is appended after the token's last variable; the existing storage layout, the external interface and the stored `maxRemovalBps` are unchanged.

```diff
     function _processPreviousRemoval(TaxRules.Tier tier) private {
         uint256 gross = pendingRemovalGross;
-        if (gross == 0 || !cachedPriceHealthy) return;
+        if (gross == 0 || !cachedPriceHealthy || _lastRemovalBlock == block.number) return;
         (uint256 base, uint256 quote) = _settlementReserves();
 
         if (!_pairIsSynced(base, quote)) return;
         bool stopped =
             burnPermanentlyStopped || totalSupply.sub(balanceOf[DEAD]) <= CIRCULATING_FLOOR;
+        uint256 capBps = maxRemovalBps > REMOVAL_CAP_BPS ? REMOVAL_CAP_BPS : maxRemovalBps;
         (uint256 processed, uint256 burn, uint256 reward) =
-            TaxRules.cappedRemoval(gross, tier, base, stopped, base.mul(maxRemovalBps).div(10_000));
+            TaxRules.cappedRemoval(gross, tier, base, stopped, base.mul(capBps).div(10_000));
         pendingRemovalGross = gross.sub(processed);
         if (burn != 0) _move(pair, DEAD, burn);
         if (reward != 0) _move(pair, incentivePool, reward);
         if (burn != 0 || reward != 0) {
+            _lastRemovalBlock = block.number;
             ISettlementPair(pair).sync();
             (uint256 newBase, uint256 newQuote) = _settlementReserves();
             require(newBase == base.sub(burn).sub(reward) && newQuote == quote, "SKC: removal sync");
```

```diff
             emit AirdropCreated(recipient, unit, airdropCounter);
         }
     }
+
+    // Fix: the pair's SKC may be removed at most once per block, and by at most 1% of its
+    // reserve, whatever maxRemovalBps was configured to. New state is appended after the last
+    // existing variable, so the storage layout of the deployed token is unchanged.
+    uint256 private constant REMOVAL_CAP_BPS = 100;
+    uint256 private _lastRemovalBlock;
 }
```

**Why it stops the exploit.** The drain needs one removal to take the pair's whole SKC reserve, so that 10,000 SKC can then be swapped for all of its WBNB. Against the patched token the same steps go like this. The six helper transfers still count as sales and still raise `pendingRemovalGross` to 2,582,458,709.87 SKC. The first of them settles the removal owed for the 2,493,721.45 SKC of ordinary sales that were pending at the fork block: 997,488.58 SKC leave the pair, the same amount as on the original code, and block 140,046,775 has had its removal. When the trigger sells its 10,000 SKC inside the flash loan, `_processPreviousRemoval` returns without touching the pair. The swap for the pair's whole WBNB reserve then fails PancakeSwap's K check for all 16 buy sizes the exploit tries, and `attack()` reverts with `no buy size leaves SKC in the pair`. The pair keeps 255.875365279393943058 WBNB (it held 112.489543107186382561 WBNB at the fork block) and 4,102,454,466.83 SKC. The attacker holds the SKC it bought and has 167.283661597497399613 WBNB less than the 200 WBNB it started with.

Both limits are needed. On the original code every sale settles a removal, and a seller can sell again in the same block after a `pair.sync()`: in the control test the first sale of a block removes 1,032,983,483.95 SKC from the pair in one call, and a second sale in that block removes SKC again. A cap per call could therefore be applied many times in one block. A once-per-block rule without a cap would still let that one removal be the whole reserve. With both, the first sale of the block after the helper sales removes 41,024,544.67 SKC, which is 1% of the 4,102,454,466.83 SKC reserve, a second sale in that block removes nothing, and the next block removes at most 1% again.

The fix does not change what counts as a sale (a plain transfer to the pair still does), and it keeps the token's mechanism of removing SKC from the pair after sales. It limits how fast that mechanism can move the reserve; whether to keep the mechanism at all is a design decision for the project.

**Provenance.** Derived. No post-mortem, fix commit or fixed redeploy by the project was found, so this is our patch, written against the [verified SKCToken source](https://bscscan.com/address/0x0aa30a33538b057c5129c2ed3f837e7774b72739#code) and not something the project is known to have shipped. The incident was reported by [@exvulsec](https://x.com/exvulsec/status/2133888093392683341). An earlier draft of this section proposed only a 1% cap per call; it was replaced because of the repeated-sale path shown in the control test.

**Verified with Foundry.** The patched source ([patch/src/src/SKCToken.sol](patch/src/src/SKCToken.sol)) is compiled with the on-chain token's exact settings (solc 0.8.24, via-IR, optimizer 200 runs, cancun; the original source reproduces the deployed bytecode) and the on-chain immutables are carried over. The result ([patch/runtime/](patch/runtime/0x0aa30a33538b057c5129c2ed3f837e7774b72739.hex), 24,072 bytes against the original 24,024, under the 24,576-byte contract size limit) is etched over SKCToken at the fork block, so the token's storage, including `maxRemovalBps = 10000`, is the fork's. [test/SKC_patch.sol](test/SKC_patch.sol) runs the attack contract of [test/SKC_exp.sol](test/SKC_exp.sol) against both versions:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-SKC_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: attacker nets +37.826264225630315797 WBNB; pair WBNB 112.489543107186382561 → 1 wei |
| `test_vulnerable_everySaleInABlockRemoves` (control, original code) | PASS: the first sale of a block removes 1,032,983,483.95 SKC from the pair in one call; a second sale in the same block removes SKC again |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `no buy size leaves SKC in the pair`; the pair keeps 255.875365279393943058 WBNB and 4,102,454,466.83 SKC; attacker net −167.283661597497399613 WBNB |
| `test_patched_removalIsOncePerBlockAndCapped` (the two limits) | PASS: with 2,582,458,709.87 SKC of gross pending, the first sale of a block removes 41,024,544.67 SKC (1% of the reserve), a second sale in that block removes nothing, the next block removes at most 1% again |
| `test_patched_honestRoundTripStillWorks` (functionality) | PASS: 2 WBNB buy 112,505,253.69 SKC and the sale returns 1.141298107496296955 WBNB, the same as the PoC's control on the original code; the 2,493,721.45 SKC of pending gross is settled in full |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" lands on the `_lastRemovalBlock == block.number` check in `_processPreviousRemoval` during the trigger's sale, where the removal that used to empty the pair is skipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-SKC_exp -vv
```

`testExploit` runs the two-block attack and asserts the attacker ends above its 200 WBNB of starting capital (measured net +37.826264225630315797 WBNB) while the pair's WBNB reserve is drained to 1 wei. `testControl_BenignRoundTripNoProfit` runs the same buy-and-sell round trip across the same two blocks **without** the six helper sells that inflate `pendingRemovalGross`, and asserts it loses money — isolating the reserve removal as the sole source of profit.
