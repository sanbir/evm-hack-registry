# CoreVault — redemption pays the Pancake spot when the WBNB window is empty

<!-- non-defihacklabs -->

> **Vulnerability classes:** vuln/oracle/spot-price · vuln/defi/price-manipulation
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

The incident transaction is a contract creation. The constructor flash-borrows WBNB, sells it into the Pancake WBNB/USDT pair, and redeems a CoreVault position in the same transaction. `redeemPrincipal` converts the USD principal into BNB with `OracleLib.getAccountingPrices`.

That function writes the current Pancake spot into `wbnbAvgWindow` and then uses the window average. The window stores one sample every three minutes, and an empty window returns the spot itself. A spot that was just moved by the constructor therefore becomes the redemption price. `Treasury.payoutBnb` pulls whatever the treasury does not already hold from `InsurancePool.withdrawReserve`.

The three-source median in `_selectWbnbPerUsd` is not the function this redemption calls. The accounting path never consults the TWAP.

## The price

`getAccountingPrices` pushes the live spot, then reads the average. `_avgTimeWindow` returns that spot when the window has never been filled.

```solidity
_updateAccountingSnapshots(s);
uint256 avgW = wbnbPerUsd > 0 ? wbnbPerUsd : _avgWbnbPerUsdView(s);
wbnbPerUsd = avgW;
```

```solidity
if (w.filled == 0) return fallbackSpot;
```

`_redeemPrincipalCore` multiplies the USD principal by that rate and asks the treasury to pay BNB.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant C as New contract
    participant Pair as Pancake WBNB/USDT
    participant V as CoreVault
    participant I as InsurancePool

    A->>C: create
    C->>Pair: sell flash-borrowed WBNB
    Note over Pair: WBNB per USDT jumps
    C->>V: redeemPrincipal
    Note over V: empty WBNB window returns the new spot
    V->>I: withdrawReserve for the shortfall
    I->>A: 160.26 BNB kept after the swap is unwound
```

## Remediation

1. Do not let `getAccountingPrices` treat an empty or just-written window as a price. If `wbnbAvgWindow.filled` is below 3, revert the redemption.
2. Ignore a sample written in the same transaction as the redemption.
3. Cap the redemption rate by a previously stored observation that the caller cannot update in the same call.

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

**Provenance.** Derived. No post-mortem, fix commit or patched redeploy could be found. The incident reports ([CertiK's alert as relayed by edgeX](https://pro.edgex.exchange/en-US/news/article/corevault-flash-loan-oracle-attack-certik)) describe a flash-loan oracle attack that inflated a redemption about 33x and say the operators published no response. One correction to the sections above: at the fork block `wbnbAvgWindow` is **not** empty. It holds three samples (`filled = 3`, about 0.001429 WBNB per USD each). The trace shows `getWbnbPerUsd()` pushing the dumped spot as the newest sample, so the manipulated value is one third of the average, which is where the 33x comes from. That is also why remediation 1 above (revert below 3 samples) would not have stopped this transaction. Remediation 2 (skip a same-transaction sample) is not enough either, because a sample written in an earlier transaction stays in the window after the dump is unwound. The patch takes the WBNB price from the pair's 30-minute TWAP, which the library already computes but the accounting path never used. Only the WBNB leg changes. The OSK and FIST block windows behind deposit and yield pricing share the same design, but this redemption does not use them, so they are left as they are.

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
