# Cod3x RewardsDistributor — dust supply overflows the uint104 index and locks the claim

> **Vulnerability classes:** vuln/arithmetic/overflow · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49176-index-can-reach-typeuint104max-when-asset-totalsupply-is-dus.md -->
<!-- date: 2024-12 -->

## Key info

| | |
|---|---|
| **Protocol** | Cod3x RewardsDistributor |
| **Finding** | Spearbit, Saw-mon and Natalie, AuditVault 49176 |
| **Vulnerable code** | index update `require(newIndex <= type(uint104).max)` |
| **Harm** | 1000 DAI stuck. The dust claim reverts. A 1e18 supply pays 3e13. |
| **Chain** | local synthetic |

## TL;DR

The reward index is `emissionPerSecond * timeDelta * 10**decimals / totalBalance`. With emission `3e13`, one second, 18 decimals, and `totalBalance == 1`, the index is `3e31`. `type(uint104).max` is about `2.028e31`, so the require reverts and the claim never transfers. 1000 DAI funded into that distributor stays there. The same emission against a `1e18` supply advances the index by `3e13` and pays `3e13` to the holder.

## The vulnerable code

```solidity
return (EMISSION * timeDelta * (10 ** DECIMALS)) / totalBalance + currentIndex;

if (newIndex != oldIndex) {
    // @> VULN: dust totalBalance makes newIndex exceed uint104, so this require reverts and the claim never pays
    require(newIndex <= type(uint104).max, "Index overflow");
    rewardConfigIndex = uint104(newIndex);
}
```

Distribution end is 1 and the last update is 0, so the elapsed time is one second on both Foundry's timestamp and the playground timestamp.

## Root cause

The index scales rewards by `10**decimals / totalBalance`. A dust supply, even for a single second, blows a `uint104` index. The overflow check is inside the claim path, so the revert locks the rewards instead of skipping the update.

## Preconditions

`totalBalance` is 1 while emission and decimals are the values above. The distributor already holds the reward tokens the claim would pay.

## Attack walkthrough

1. Preview index on supply 1 is `30000000000000000000000000000000`, above `uint104` max `20282409603651670423947251286015`.
2. 1000 DAI is transferred into the dust distributor.
3. `claim` calls `updateIndex`, the require reverts, and the 1000 DAI is still there.
4. The control distributor has supply `1e18`. Its claim pays `30000000000000`.

## Diagrams

```mermaid
flowchart TD
    A["Supply is 1 and emission is 3e13"] --> B["Index becomes 3e31"]
    B --> C["VULN: uint104 require reverts"]
    C --> D["1000 DAI stays in the distributor"]
    D --> E["Supply 1e18 pays 3e13"]
```

## Impact

Reward claims and any later action that updates the index revert for as long as the dust supply is what the formula divides by. The 1000 DAI cannot be pulled out through `claim`. Depositors on a normal supply are unaffected: the control pays.

## Remediation

Skip the index update when normalized supply is below a threshold, or widen the index so this emission cannot hit the cap. Do not put a reverting overflow check on the claim path.

## Fix

**Store the reward index as a uint256 and drop the uint104 overflow require.** `rewardConfigIndex` changes from `uint104` to `uint256`, and `updateIndex` no longer requires `newIndex <= type(uint104).max`. Nothing else changes. The retyped variable keeps its own storage slot, so the layout stays the same, and the external interface is unchanged. Cod3x (now Astera) shipped this form of the fix in [commit dc023345c8](https://github.com/Astera-Finance/astera/commit/dc023345c8c850c9c415bced2901ac9be748dcd2).

```diff
-    uint104 public rewardConfigIndex;
+    uint256 public rewardConfigIndex; // FIX: the index is a uint256, as in Cod3x's fixed RewardData
@@
         if (newIndex != oldIndex) {
-            // @> VULN: dust totalBalance makes newIndex exceed uint104, so this require reverts and the claim never pays
-            require(newIndex <= type(uint104).max, "Index overflow");
-            rewardConfigIndex = uint104(newIndex);
+            // FIX: no uint104 cap on the claim path. The index is stored as a uint256 (Cod3x's fix),
+            // so a dust totalBalance raises it instead of reverting the claim
+            rewardConfigIndex = newIndex;
             currentIndex = newIndex;
             lastUpdateTimestamp = uint32(block.timestamp);
         }
```

**Why it stops the exploit.** The run depends on `claim` reverting on the supply-1 distributor. With the patch, `updateIndex` stores the index of `30000000000000000000000000000000` (3e31, above the uint104 max of `20282409603651670423947251286015`) and `claim` continues to its transfer. It pays `1 * 3e31 / 1e18 = 30000000000000` (3e13), the same amount a holder of a 1e18 supply gets. The exploit's `try` branch then reverts with `dust claim paid` and the whole run is rolled back, so 1000 DAI never sits behind a reverting claim. When the 1000 DAI is funded directly into the patched dust distributor, the claim pays 3e13 and the remaining balance stays claimable.

**Provenance.** Spearbit recommended a wider index or skipping accrual below a supply threshold. Cod3x first added a supply threshold and widened the index to `uint128` (commits [44d6340](https://github.com/Astera-Finance/astera/commit/44d6340b21b54c0ebc438a97902bbc0f91eadaed) and [807ff4e](https://github.com/Astera-Finance/astera/commit/807ff4e40d426f44e4e0ddacb5353f1ba5feded7)). It then widened `RewardData.index` to `uint256` and removed the `Index overflow` require in [dc023345c8](https://github.com/Astera-Finance/astera/commit/dc023345c8c850c9c415bced2901ac9be748dcd2), and removed the thresholds in [c6b7382](https://github.com/Astera-Finance/astera/commit/c6b738273379861151165535a79dc55118adc690). The current `RewardsDistributor` keeps the uncapped `uint256` index. The patch applies that final form to this PoC's reduced distributor.

**Verified with Foundry.** Patched source: [patch/src/test/49176-index-can-reach-typeuint104max-when-asset-totalsupply-is-dus.sol](patch/src/test/49176-index-can-reach-typeuint104max-when-asset-totalsupply-is-dus.sol). Tests: [test/49176-index-can-reach-typeuint104max-when-asset-totalsupply-is-dus_patch.sol](test/49176-index-can-reach-typeuint104max-when-asset-totalsupply-is-dus_patch.sol).

```bash
cd 49176-index-can-reach-typeuint104max-when-asset-totalsupply-is-dus_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_dust_index_locks_rewards` (control, original code) | PASS: index 3e31 > uint104 max, the claim reverts, 1000 DAI stuck, control pays 3e13 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the run reverts with `dust claim paid` and nothing moves. With 1000 DAI funded, the dust claim pays 3e13 and stores the index as 3e31 |
| `test_patched_claimStillPaysOnce` (functionality) | PASS: a 1e18 supply pays 3e13 once, and a second claim after the distribution end pays 0. A holder of 1 of a supply of 2 gets 1.5e13 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to the uncapped index store in `updateIndex`, which the supply-1 claim now passes on its way to paying 3e13.

## How to reproduce

```bash
cd 49176-index-can-reach-typeuint104max-when-asset-totalsupply-is-dus_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49176-index-can-reach-typeuint104max-when-asset-totalsupply-is-dus.md
- Spearbit report: https://github.com/spearbit/portfolio/blob/master/pdfs/Cod3x-Spearbit-Security-Review-December-2024.pdf
- The finding says Cod3x fixed this in PR 34.
