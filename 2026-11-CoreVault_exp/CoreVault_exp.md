# CoreVault Exploit — The "Average Price" Had Only Three Values, and Anyone Could Add One

<!-- non-defihacklabs -->

> **Vulnerability classes:** vuln/oracle/manipulable-twap · vuln/oracle/price-manipulation · vuln/oracle/spot-price
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). The trace forks BNB Chain at block 131,507,809 and `[PASS] testExploit` pays the attacker 160.257898629710162994 BNB. The insurance pool loses 259.092783959966824034 BNB.

---

## Key info

| | |
|---|---|
| **Loss** | **259.092783959966824034 BNB** leaves InsurancePool. The attacker keeps **160.257898629710162994 BNB** after unwinding the swap |
| **CoreVault** | [`0x302f5084ba0e4a2d4de5e6bc5dd5247028f5d674`](https://bscscan.com/address/0x302f5084ba0e4a2d4de5e6bc5dd5247028f5d674), proxy to `0x11d9df62e9c2919cbe583387473c36d0b894fe21` |
| **InsurancePool** | [`0xf40e0d525003fb6c6a9a7d79734a87a465053df1`](https://bscscan.com/address/0xf40E0d525003FB6C6a9a7D79734a87a465053Df1) |
| **Attacker** | [`0xd3565b191b28b49cc517189b984dacdb1ff05304`](https://bscscan.com/address/0xD3565b191b28B49Cc517189B984dacDB1FF05304) |
| **Attack tx** | [`0x072a10a579e2a8afa26a681205a2aaaa38f74bcb9d1064b12bd9e9ebe2c598b3`](https://bscscan.com/tx/0x072a10a579e2a8afa26a681205a2aaaa38f74bcb9d1064b12bd9e9ebe2c598b3), creation, block 131,507,810 |
| **Chain / block / date** | BNB Chain / fork block **131,507,809** / 2026-11-03 |

## TL;DR

CoreVault pays its users in BNB. To protect the price, it uses the **average of the last three prices** from PancakeSwap. But three
is very few. And **anyone can add a new price**, at any moment, if the last one is older than three minutes. The attacker pushed the
market price to a crazy value for a moment, added this value as the third price, and got their payment at the wrong average.

1. The attacker borrows WBNB with a flash loan and sells 195,000 WBNB on PancakeSwap. For a moment, one BNB seems to cost about $7
   instead of about $700.
2. They call `getWbnbPerUsd()`. This public function saves the wrong price. The average is now about **$21 for one BNB**.
3. In the same transaction they take their deposit of about 5,480 USD out. At $21 per BNB, this is **260.22 BNB**. The correct
   amount is 7.84 BNB.
4. They undo the trade on PancakeSwap and repay the loan. **160.26 BNB** remain.

> The saved run says only that the tests pass ([output.txt:409-410](output.txt#L409-L410)). The prices come from our tests of the
> original contract. See the Fix section.

## The price

The library stores how many WBNB you get for one USD. The window has space for three values:

```solidity
function _pushTimeSample(TimeWindow storage w, uint256 sample) private {
    if (w.lastTs != 0 && blockTs - w.lastTs < WBNB_SNAPSHOT_INTERVAL) return;   // 3 minutes
    w.sample0 = w.sample1;
    w.sample1 = w.sample2;
    w.sample2 = sample;                       // ⚠️ the price of this moment, from anyone
```

```solidity
return (w.sample0 + w.sample1 + w.sample2) / w.filled;    // ⚠️ one wrong value is a third of the result
```

(`OracleLib.sol`, lines 275-294. The source is part of
[CoreVaultLogicFacet.standard-input.json](patch/verified/CoreVaultLogicFacet.standard-input.json).)

| | WBNB for 1 USD | Price of one BNB |
|---|---:|---:|
| Value 1 | 0.001429 | about $700 |
| Value 2 | 0.001429 | about $700 |
| **Value 3, from the attacker** | **0.139586** | **about $7** |
| **Average** | **0.047481** | **about $21** |

The average is 33 times too high. So the payment is 33 times too high.

**The real cause is that a price of a single moment gets into the average.** A good average looks at the price over a long time. Then
a value that exists for one second has almost no weight. The library already calculates such a price over 30 minutes. But the
function for payments didn't use it.

### What is not the cause

- **An empty window.** An older version of this page said that the window had no values, so the contract used the current price
  directly. In fact, it had three correct values before the attack. This is why the price was 33 times too high, and not 98
  times.
- **The insurance pool.** It pays what the vault asks for. It can't know that the price is wrong.
- **The flash loan.** It only gives the money for the large trade.

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker's contract
    participant P as PancakeSwap WBNB/USDT
    participant V as CoreVault
    participant I as InsurancePool

    A->>P: sell 195,000 WBNB (flash loan)
    Note over P: one BNB seems to cost $7
    A->>V: getWbnbPerUsd()
    rect rgb(255,235,238)
    Note over V: saves this price as the third value<br/>average: $21 for one BNB
    end
    A->>V: redeemPrincipal()
    V->>I: I need BNB for this payment
    I-->>A: 260 BNB for about 5,480 USD
    A->>P: buy the WBNB back, repay the loan
    Note over A: 160.26 BNB remain
```

```mermaid
flowchart TD
    S["Wrong price for one second"] --> Q{"How is the average built?"}
    Q -- "3 saved values (original)" --> X["One third of the result is wrong"]
    X --> X2["The payment is 33 times too high"]
    Q -- "price over 30 minutes (fixed)" --> G["One second has no weight"]
    G --> G2["The payment is correct: 7.84 BNB"]

    style Q fill:#fff3e0,stroke:#ef6c00
    style X fill:#ffcdd2,stroke:#c62828
    style X2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#c8e6c9,stroke:#2e7d32
    style G2 fill:#c8e6c9,stroke:#2e7d32
```

## Remediation

1. **Use a real time-weighted price**, over 30 minutes or more. See the Fix section.
2. **Never save the current price of a pool as a value for an average.** Anyone can move it for a moment.
3. **Compare with a second source**, for example Chainlink. If both differ a lot, stop.
4. **Limit each payment.** A deposit of 5,480 USD should never be worth 260 BNB.

---

## Fix

**Price CoreVault accounting in WBNB from the Pancake TWAP, not caller-written spot samples.** `OracleLib.getAccountingPrices` now refreshes the cumulative-price TWAP of the WBNB/USDT pair that the library already keeps (`updateWbnbTwap`, at least 30 minutes between updates) and returns `wbnbTwapPerUsd` as the WBNB accounting price, instead of the average of `wbnbAvgWindow`. Two lines change. Storage layout, the library's functions and every caller stay as they are. If no TWAP has been computed yet, the price is 0 and the callers revert with `CoreVault_PriceUnavailable`, as they already do for a missing price.

```diff
     if (s.wbnbPerUsd > 0) wbnbPerUsd = s.wbnbPerUsd;
 
     _updateAccountingSnapshots(s);
-
-    uint256 avgW = wbnbPerUsd > 0 ? wbnbPerUsd : _avgWbnbPerUsdView(s);
+    updateWbnbTwap(s);
+    uint256 avgW = wbnbPerUsd > 0 ? wbnbPerUsd : s.wbnbTwapPerUsd;
     wbnbPerUsd = avgW;
```

**Why it stops the exploit.** The attack dumps 195,000 flash-borrowed WBNB into the pair, which moves the spot from 0.001429 to 0.139586 WBNB per USD. It then calls `CoreVault.getWbnbPerUsd()`, and the last sample is more than 3 minutes old, so that call writes the dumped spot as the third sample. The redemption then reads the window average, 0.047481 WBNB per USD, about 33x the market rate, and InsurancePool pays 260.22 BNB for a 5,480 USD position. A Pancake pair's cumulative price is updated at the first trade of a block with the reserves from before that trade, so the dump adds nothing to it. The TWAP read in the same transaction stays at the market rate (0.001431 WBNB per USD in the test), and the redemption pays 7.84 BNB. That does not cover the dump's swap loss, so the creation cannot repay its flash loan and reverts. At the fork block itself the WBNB TWAP has never been initialized. There the price is 0: the exploit's own check reverts before it redeems, and a direct redemption reverts with `CoreVault_PriceUnavailable`.

**Provenance.** Derived. No post-mortem, fix commit or patched redeploy could be found. The incident reports ([CertiK's alert as relayed by edgeX](https://pro.edgex.exchange/en-US/news/article/corevault-flash-loan-oracle-attack-certik)) describe a flash-loan oracle attack that inflated a redemption about 33x and say the operators published no response. At the fork block `wbnbAvgWindow` is **not** empty. It holds three samples (`filled = 3`, about 0.001429 WBNB per USD each). The trace shows `getWbnbPerUsd()` pushing the dumped spot as the newest sample, so the manipulated value is one third of the average, which is where the 33x comes from. That is also why a check for fewer than 3 samples would not have stopped this transaction. Skipping a sample from the same transaction is not enough either, because a sample written in an earlier transaction stays in the window after the dump is unwound. The patch takes the WBNB price from the pair's 30-minute TWAP, which the library already computes but the accounting path never used. Only the WBNB leg changes. The OSK and FIST block windows behind deposit and yield pricing share the same design, but this redemption does not use them, so they are left as they are.

**Verified with Foundry.** The library at `0xb5ecba…77de` is not verified on BscScan, but `OracleLib.sol` is part of the verified source of the CoreVault logic facet ([patch/verified/CoreVaultLogicFacet.standard-input.json](patch/verified/CoreVaultLogicFacet.standard-input.json)). [patch/build-runtime.py](patch/build-runtime.py) checks that this source recompiles to the deployed library runtime byte for byte, compiles [patch/src/src/core/OracleLib.sol](patch/src/src/core/OracleLib.sol) and writes [patch/runtime/0xb5ecba5212b0298de25537b817de9da870ab77de.hex](patch/runtime/0xb5ecba5212b0298de25537b817de9da870ab77de.hex). [test/CoreVault_patch.sol](test/CoreVault_patch.sol) etches that runtime over the library, which patches every contract that delegatecalls it.

```bash
python3 patch/build-runtime.py
_shared/run_poc.sh 2026-11-CoreVault_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_redeemsAtDumpedSpot` (control, original code) | PASS: average used 0.047481 WBNB per USD (market 0.001429); attacker gains 160.257898629710162994 BNB, InsurancePool loses 259.092783959966824034 BNB |
| `test_vulnerable_spotDumpMovesAccountingPrice` (control) | PASS: `getWbnbPerUsd()` goes from 0.001429 to 0.047481 after a 195,000 WBNB dump |
| `test_patched_exploitBlocked` (same attack, patched code, fork block) | PASS: the creation reverts; attacker and InsurancePool balances unchanged; a direct redemption reverts with `CoreVault_PriceUnavailable` |
| `test_patched_exploitBlockedWithLiveTwap` (same attack after a 31-minute TWAP) | PASS: the redemption pays 7.84 BNB, the flash loan cannot be repaid, and the creation reverts; balances unchanged |
| `test_patched_accountingPriceIgnoresSpotDump` (functionality) | PASS: accounting price 0.001431 WBNB per USD (TWAP, within 1% of the market rate), unchanged after a 195,000 WBNB dump |
| `test_patched_honestRedemptionPaysTwapRate` (functionality) | PASS: the same position redeemed without a dump pays 7.837099274025842616 BNB = 5,478.31 USD x TWAP |

The EVM Playground above has no **Patched** mode for this hack: the library is not verified at its own address, and the Playground has no source view for it, the vault or the facet.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-11-CoreVault_exp -vv
```

`testExploit` creates the incident contract from its public init code. `testWrapperPaysAttacker` does the same creation from a second contract and checks that the BNB still arrives at the attacker.
