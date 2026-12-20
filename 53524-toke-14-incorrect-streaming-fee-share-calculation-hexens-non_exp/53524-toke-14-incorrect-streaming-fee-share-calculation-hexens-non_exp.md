# Tokemak: streaming fee on total assets pays the sink 99999999999999999999

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/defi/fee-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53524-toke-14-incorrect-streaming-fee-share-calculation-hexens-non.md -->
<!-- date: 2024-07 -->

## Key info

| | |
|---|---|
| **Protocol** | Tokemak |
| **Finding** | Hexens TOKE-14, AuditVault 53524 |
| **Vulnerable code** | `FeeVault._mintStreamingFee` |
| **Harm** | A 10 percent fee on 1000 assets, of which only 100 is profit, mints shares that redeem for 99999999999999999999. The profit-based fee redeems for 10. |
| **Chain** | local synthetic |

## TL;DR

`_calculateSharesToMintFeeCollection` prices the streaming fee from `totalAssets`. The sink is minted `111111111111111111111` shares and redeems `99999999999999999999` assets. A fee on the 100 of profit pays 10.

## The vulnerable code

```solidity
        // @> VULN: fee assets are totalAssets times the fee bps, not the profit
        uint256 feeAssets = assets * feeBps / FEE_DIVISOR;
```

## Root cause

The share formula uses the whole asset balance. The streaming fee is supposed to apply to profit only.

## Preconditions

The vault has 1000 assets and 1000 shares. Profit inside the total is 100. The fee is 1000 basis points.

## Attack walkthrough

1. Load 1000 assets and 1000 shares. See [output.txt](output.txt).
2. Charge the streaming fee.
3. The vulnerable branch mints `111111111111111111111` shares.
4. Those shares redeem for `99999999999999999999` assets.
5. The sink's token balance is that amount.
6. The fixed branch, which uses profit times the fee, pays 10.

## Diagrams

```mermaid
flowchart TD
    A["1000 assets and 100 profit"] --> B["Fee uses total assets"]
    B["Fee uses total assets"] --> C["Sink is minted 111111111111111111111 shares"]
    C["Sink is minted 111111111111111111111 shares"] --> D["Redeem pays 99999999999999999999"]
    D["Redeem pays 99999999999999999999"] --> E["Fair fee would pay 10"]
```

## Impact

LPs give up about 90 more assets than the 10 the profit fee would take. The fixed mulDiv on profit pays exactly 10.

## Remediation

Mint `profit * feeBps * supply / (totalAssets * FEE_DIVISOR - profit * feeBps)`, rounding up.

## Fix

**Price the streaming fee from profit, not total assets.** `_mintStreamingFee` now passes `profit` as the fee base of `_calculateSharesToMintFeeCollection`, and the helper computes `feeAssets` from that amount. Storage layout and the `chargeAndRedeem` interface stay the same. This is the fix Tokemak shipped ([commit a3bc0c6](https://github.com/Tokemak/v2-core-pub/commit/a3bc0c63bc647c13f89474a17c5a4e23c4bb85cc)).

```diff
-    function _calculateSharesToMintFeeCollection(uint256 feeBps, uint256 assets, uint256 supply)
+    function _calculateSharesToMintFeeCollection(uint256 feeBps, uint256 amountForFee, uint256 assets, uint256 supply)
         internal
         pure
         returns (uint256)
     {
-        // @> VULN: fee assets are totalAssets times the fee bps, not the profit
-        uint256 feeAssets = assets * feeBps / FEE_DIVISOR;
-        return feeAssets * supply / (assets - feeAssets);
+        // FIX: fee assets are amountForFee (profit) times the fee bps, not totalAssets
+        uint256 feeAssets = amountForFee * feeBps / FEE_DIVISOR;
+        return (feeAssets * supply + (assets - feeAssets) - 1) / (assets - feeAssets);
     }
...
-            streamingFeeShares = _calculateSharesToMintFeeCollection(streamingFeeBps, assets, currentTotalSupply);
+            streamingFeeShares = _calculateSharesToMintFeeCollection(streamingFeeBps, profit, assets, currentTotalSupply);
```

**Why it stops the exploit.** The same `chargeAndRedeem` still loads 1000 assets and 1000 shares and still takes a 10 percent streaming fee on 100 of profit. `feeAssets` is now 10, so the sink is minted 10101010101010101011 shares that redeem for 10. `run()` then requires the minted amount to be 111111111111111111111, reverts with `shares`, and the payout rolls back. The sink holds 0.

**Provenance.** Hexens recommended replacing the helper call with `Math.mulDiv(fees, currentTotalSupply, (totalAssets * FEE_DIVISOR) - fees, Rounding.Up)` ([Hexens report](https://hexens.io/audit-reports/tokemak-autopilot-core-contracts-may-2024), finding TOKE-14). Tokemak instead kept the helper and changed its fee base in [commit a3bc0c6](https://github.com/Tokemak/v2-core-pub/commit/a3bc0c63bc647c13f89474a17c5a4e23c4bb85cc): `_mintStreamingFee` calls `_calculateSharesToMintFeeCollection(streamingFeeBps, profit, totalAssets, currentTotalSupply)`, and `feeTotalAssets` is `feeBps * amountForFee / FEE_DIVISOR`. The helper already rounded up. The PoC stores unpadded `profit` and uses an unpadded share formula, so the patch passes `profit` as `amountForFee` and keeps the PoC's asset units.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53524-toke-14-incorrect-streaming-fee-share-calculation-hexens-non.sol](patch/src/test/53524-toke-14-incorrect-streaming-fee-share-calculation-hexens-non.sol); [test/53524-toke-14-incorrect-streaming-fee-share-calculation-hexens-non_patch.sol](test/53524-toke-14-incorrect-streaming-fee-share-calculation-hexens-non_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_total_assets_fee_pays_the_sink_99999999999999999999` (control, original code) | PASS: sink paid 99999999999999999999, shares 111111111111111111111 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `shares`; patched charge mints 10101010101010101011 shares and pays 10 |
| `test_patched_streamingFeeOnProfitStillWorks` (functionality) | PASS: 10 percent of 100 profit pays 10 and leaves 990 in the vault; zero profit pays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed vault. "Go to the fix" stops on the `feeAssets` line that now uses profit.

## How to reproduce

```bash
cd 53524-toke-14-incorrect-streaming-fee-share-calculation-hexens-non_exp
forge test -vv
```
