# Fungify liquidation reverts after interest was already accrued in the block

> **Vulnerability classes:** vuln/logic/liquidation-freshness · vuln/dos/blocked-liquidation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62381-fng-15-cerc721-liquidation-will-always-revert-if-interest-st.md -->
<!-- date: 2023-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 of collateral is not seized. Liquidation reverts because a same-block accrue returns 0 |
| **Vulnerable contract** | `CToken.liquidate` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | accrueInterest returns 0 on the same-block short-circuit and the freshness check treats that as stale |

```mermaid
flowchart TD
    A["First accrueInterest in the block stores the block and returns 2 ether"] --> B["Second accrue hits the short-circuit"]
    B --> C["The short-circuit returns 0"]
    C --> D["VULN freshness check sees the zero rate and reverts"]
    D --> E["100 of collateral stays in the market"]
    B --> F["Control returns the stored 2 ether rate"]
    F --> G["Liquidation seizes the 100"]
```

## TL;DR

`liquidate` uses the return value of `accrueInterest` as the exchange rate. If this block already accrued, `accrueInterest` returns 0. The freshness check reverts when that rate is 0.

The market holds 100 of collateral and an exchange rate of 2 ether. The first accrue in the transaction returns 2 ether and records the block. The liquidation's accrue then returns 0, and `LiquidateFreshnessCheck` reverts. `collateral` is still 100 and nothing is seized.

The fixed accrue returns the stored exchange rate on that short-circuit. Liquidation seizes the 100.

## The vulnerable code

```solidity
if (accrualBlockNumber == currentBlockNumber) {
    return NO_ERROR;
}
if (accrualBlockNumber != block.number || assetsExchangeRate == 0) {
    lastSeized = assetsExchangeRate; // @> VULN: the same-block accrue returned 0, so the 100 is not seized
    return 0;
}
```

`NO_ERROR` is 0. The quoted `_liquidateBorrow` reverts with `LiquidateFreshnessCheck` on that 0. This model takes the same branch and returns without seizing.

## Impact

A liquidation that should seize 100 of collateral reverts. The collateral stays in the market. Calling `accrueInterest` earlier in the same block is enough to cause it.

## Fix

**Return the stored exchange rate from accrueInterest's same-block short-circuit.** When the
block was already accrued, `accrueInterest()` returns `exchangeRate` instead of `NO_ERROR` (0).
Only that line changes; the freshness check in `liquidate`, the storage layout and the interface
stay as they were.

```diff
     function accrueInterest() public returns (uint256) {
         uint256 currentBlockNumber = block.number;
         if (accrualBlockNumber == currentBlockNumber) {
-            return NO_ERROR; // quoted short-circuit: rate is not returned
+            return exchangeRate; // FIX: the short-circuit returns the stored rate, not NO_ERROR (0)
         }
         accrualBlockNumber = currentBlockNumber;
         return exchangeRate;
```

**Why it stops the exploit.** The attack is one extra `accrueInterest()` before the liquidation
in the same block. With the fix the liquidation's accrue still takes the short-circuit, but it
returns 2 ether instead of 0, so the freshness check passes and `liquidate` seizes the 100 of
collateral. The PoC's `require(seized == 0, "liquidation paid")` then reverts, the run is rolled
back and no UNSEIZED is marked.

**Provenance.** Hexens' remediation offers two options: return the exchange rate from the
short-circuit, or handle the case in `_liquidateBorrow`. The finding is marked Fixed, but
Fungify's code and fix commit are not public, so the patch applies the first option, the same
change the PoC's `CTokenFixed` control models.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62381-fng-15-cerc721-liquidation-will-always-revert-if-interest-st.sol](patch/src/test/62381-fng-15-cerc721-liquidation-will-always-revert-if-interest-st.sol);
[test/62381-fng-15-cerc721-liquidation-will-always-revert-if-interest-st_patch.sol](test/62381-fng-15-cerc721-liquidation-will-always-revert-if-interest-st_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_same_block_accrue_blocks_liquidation` (control, original code) | PASS: collateral stays at 100, seize amount 0, 100 UNSEIZED marked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `liquidation paid`; replayed step by step, the same-block accrue returns 2 ether and the liquidation seizes 100, leaving 0 collateral |
| `test_patched_firstLiquidationInBlockSeizes` (functionality) | PASS: a liquidation with no earlier accrue seizes the 100 and records the block |
| `test_patched_accrueStillTracksBlocks` (functionality) | PASS: the short-circuit leaves the stored block unchanged; the next block records the new block and liquidation still seizes 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed market. "Go to the fix" stops on the short-circuit that now returns
the stored rate.
