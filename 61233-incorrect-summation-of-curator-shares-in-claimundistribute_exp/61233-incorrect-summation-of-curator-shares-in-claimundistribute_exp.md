# Suzaku: Undistributed-rewards sum double-counts a multi-vault curator, stranding reward tokens

> **Vulnerability classes:** vuln/reward-accounting · vuln/double-counting · vuln/stranded-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61233-incorrect-summation-of-curator-shares-in-claimundistributedr.md -->

## Root cause

`totalDistributedShares += curatorShares[epoch][curator]` is summed once PER OWNED VAULT, so a curator owning two vaults is counted twice. That inflates totalDistributedShares, shrinking `undistributedRewards = totalRewards - mulDiv(totalRewards, totalDistributedShares, 10000)`, so the distributor claims 30,000 instead of 40,000 — 10,000 tokens are permanently stranded.

```solidity
        // Sum curator shares
        for (uint256 i = 0; i < vaults.length; i++) {
            address curator = VaultTokenized(vaults[i]).owner();
            totalDistributedShares += curatorShares[epoch][curator]; // @> counts each curator once PER OWNED VAULT, inflating the total
        }
```

## Why it's exploitable here

- The share summation iterates vaults, not curators, so a curator owning N vaults contributes N times.
- An inflated `totalDistributedShares` makes `undistributedRewards = totalRewards - mulDiv(totalRewards, totalDistributedShares, 10000)` too small.
- The under-claimed remainder stays permanently stuck in the Rewards contract.

## Attack path

```mermaid
flowchart TD
  A["One curator owns two vaults"] --> B["totalDistributedShares += curator shares per vault"]
  B --> C["Curator counted twice (inflated total)"]
  C --> D["undistributedRewards understated"]
  D --> E["Distributor claims 30,000 of 40,000"]
  E --> F["10,000 reward tokens stranded"]
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `Rewards`:

1. **Line 171** — **VULN.** totalDistributedShares double-counts a curator who owns multiple vaults, inflating the distributed total.
2. **Line 174** — undistributedRewards = totalRewards - mulDiv(totalRewards, totalDistributedShares, 10000) is understated.
3. **Line 177** — the distributor receives only 30,000; the remaining 10,000 stays stuck in the Rewards contract.

## PoC

Registry (Foundry, local deploy — exploit path + a fixed-variant control):

```bash
cd 61233-incorrect-summation-of-curator-shares-in-claimundistribute_exp
forge test -vv
```

Expected: both tests PASS — the exploit test sets up a two-vault curator and asserts 10,000 stranded; the fixed summation lets the distributor claim the full 40,000. The browser EVM Playground is served at `/hacks/61233-incorrect-summation-of-curator-shares-in-claimundistribute/`.

## Remediation

Sum each curator's shares once per curator (dedupe by curator), not once per owned vault.

## Fix

**Count each curator's epoch shares once in claimUndistributedRewards.** `claimUndistributedRewards` now adds `curatorShares[epoch][curator]` only the first time that curator appears among the epoch's vaults. Storage layout and the external interface stay the same. `RewardsFixed` in the PoC file is unchanged.

This is the unique-curator summation Suzaku shipped ([commit 8f4adaa](https://github.com/suzaku-network/suzaku-core/pull/155/commits/8f4adaaca91402b1bde166f2d02c3ac9d72fc96c)). The protocol records unique curators in `_epochCurators` while vault shares are stored, then iterates that set at claim time. This PoC has no share-calculation path and no `EnumerableSet`, so the patch applies the same unique-curator count at claim time with a local seen list.

```diff
-        // Sum curator shares
+        // Sum curator shares (unique curators)
+        address[] memory uniqueCurators = new address[](vaults.length);
+        uint256 uniqueCount;
         for (uint256 i = 0; i < vaults.length; i++) {
             address curator = VaultTokenized(vaults[i]).owner();
-            totalDistributedShares += curatorShares[epoch][curator]; // @> counts each curator once PER OWNED VAULT, inflating the total
+            bool seen;
+            for (uint256 j = 0; j < uniqueCount; j++) {
+                if (uniqueCurators[j] == curator) {
+                    seen = true;
+                    break;
+                }
+            }
+            if (!seen) {
+                uniqueCurators[uniqueCount] = curator;
+                uniqueCount++;
+                totalDistributedShares += curatorShares[epoch][curator];
+            }
         }
```

**Why it stops the exploit.** One curator owns both vaults, and `curatorShares[1][curator]` is already the 1000 bp total. The patched loop adds that 1000 bp once, so `totalDistributedShares` is 1000 + 4000 + 1000 = 6000 bp. `claimUndistributedRewards` pays 40,000 of the 100,000 pool, the Rewards contract keeps the distributed 60,000, and the marker records 0 stranded. On the original code the same claim paid 30,000 and left 10,000 stuck.

**Provenance.** Cyfrin recommended tracking unique curators and iterating them in `claimUndistributedRewards`. Suzaku shipped that approach in commit 8f4adaa (`_epochCurators` plus a claim-time loop over unique curators). The patch keeps the shipped unique-count rule and implements it inside this PoC's `Rewards.claimUndistributedRewards`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61233-incorrect-summation-of-curator-shares-in-claimundistribute.sol](patch/src/test/61233-incorrect-summation-of-curator-shares-in-claimundistribute.sol); [test/61233-incorrect-summation-of-curator-shares-in-claimundistribute_patch.sol](test/61233-incorrect-summation-of-curator-shares-in-claimundistribute_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_curatorSharesDoubleCounted_undercountsUndistributed` (control, original code) | PASS: distributor claims 30,000; 10,000 stranded; Rewards keeps 70,000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: distributor claims 40,000; marker records 0; Rewards keeps 60,000 |
| `test_patched_claimCountsEachCuratorOnce` (honest claims) | PASS: two vaults of one curator claim 40,000; two distinct curators each counted once, claim 30,000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `Rewards`. "Go to the fix" stops on the second vault, where `if (!seen)` skips adding the curator share again.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61233-incorrect-summation-of-curator-shares-in-claimundistributedr.md
