# Suzaku counts one curator's share twice and locks 1,000 of the epoch's reward tokens

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61233-incorrect-summation-of-curator-shares-in-claimundistributedr.md -->
<!-- date: 2025-07 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000 reward tokens left in the contract. The distributor is paid 2,000 instead of 3,000 |
| **Vulnerable contract** | `Rewards.claimUndistributedRewards` |
| **Attacker EOA** | `0x0000000000000000000000000000000000061233` (the rewards distributor) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-07 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Curator total is added once per vault the curator owns |

## TL;DR

`curatorShares[epoch][curator]` already stores that curator's total. `claimUndistributedRewards` adds it again for every vault the curator owns. Two vaults turn 1,000 bp into 2,000 bp, so the summed shares are 8,000 instead of 7,000. Of 10,000 reward tokens, the distributor is paid 2,000 rather than 3,000. After the operator, both vaults, and the curator take their real shares, 1,000 tokens have no claimant. Counting the curator once pays the distributor 3,000 and leaves a zero balance.

## Background

Cyfrin's July 2025 Suzaku Core review. Undistributed rewards are whatever basis points were not assigned to operators, vaults, or curators. The curator figure is accumulated once, across every vault that curator owns, and then the claim loop walks vaults again.

## The vulnerable code

```solidity
// @> VULN: curatorShares already stores the curator's total, but it is added again for every vault they own
for (uint256 i = 0; i < vaults.length; i++) {
    address curatorOwner = VaultTokenized(vaults[i]).owner();
    totalDistributedShares += curatorShares[epoch][curatorOwner];
}
```

Both vaults return the same owner. The stored share is 1,000 bp. The loop adds 2,000 bp. Operator 2,000 plus two vaults at 2,000 plus that double count is 8,000 bp.

## Root cause

The mapping is a total, and the loop treats it as a per-vault value. The second add does not correspond to any second claim the curator can make.

## Preconditions

- One curator owns two vaults that were active in the epoch.
- Stored shares are operator 2,000 bp, each vault 2,000 bp, curator 1,000 bp.
- The epoch is funded with 10,000 reward tokens.
- The distributor calls `claimUndistributedRewards`. Individual claimants then take their stored shares once.

## Attack walkthrough

1. 10,000 reward tokens are minted into the rewards contract.
2. The distributor claims. The curator loop runs twice.
3. `totalDistributedShares` is 8,000. Undistributed rewards are 2,000, not 3,000.
4. The operator claims 2,000, each vault claims 2,000, and the curator claims 1,000.
5. 1,000 tokens are still in the contract. No remaining share points at them.
6. The control adds the curator once. The distributor receives 3,000 and the contract balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["One curator owns two vaults and has 1,000 bp stored once"] --> B["claimUndistributedRewards walks every vault"]
    B --> C["VULN: the same 1,000 bp is added for vault 1 and vault 2"]
    C --> D["Summed shares are 8,000 bp instead of 7,000"]
    D --> E["Distributor is paid 2,000. After real claims, 1,000 tokens have no owner"]
    B --> F["Control adds the curator once"]
    F --> G["Control pays the distributor 3,000 and leaves a zero balance"]
```

## Impact

1,000 of the 10,000 reward tokens stay in the contract after every party with a stored share has claimed. The distributor is short 1,000 tokens relative to the fair undistributed amount. The control pays that 1,000 to the distributor and empties the contract.

## Remediation

Iterate the unique curator addresses for the epoch, and add `curatorShares[epoch][curator]` once per curator.

## Fix

**Count each curator's epoch shares once in claimUndistributedRewards.** `claimUndistributedRewards` now adds `curatorShares[epoch][curatorOwner]` only the first time that curator appears among the epoch's vaults. Storage layout and the external interface stay the same. `RewardsFixed` in the PoC file is unchanged.

This is the unique-curator summation Suzaku shipped ([commit 8f4adaa](https://github.com/suzaku-network/suzaku-core/pull/155/commits/8f4adaaca91402b1bde166f2d02c3ac9d72fc96c)). The protocol records unique curators in `_epochCurators` while vault shares are stored, then iterates that set at claim time. This PoC has no share-calculation path and no `EnumerableSet`, so the patch applies the same unique-curator count at claim time with a local seen list.

```diff
-        // @> VULN: curatorShares already stores the curator's total, but it is added again for every vault they own
+        // Sum curator shares (unique curators)
+        address[] memory uniqueCurators = new address[](vaults.length);
+        uint256 uniqueCount;
         for (uint256 i = 0; i < vaults.length; i++) {
             address curatorOwner = VaultTokenized(vaults[i]).owner();
-            totalDistributedShares += curatorShares[epoch][curatorOwner];
+            bool seen;
+            for (uint256 j = 0; j < uniqueCount; j++) {
+                if (uniqueCurators[j] == curatorOwner) {
+                    seen = true;
+                    break;
+                }
+            }
+            if (!seen) {
+                uniqueCurators[uniqueCount] = curatorOwner;
+                uniqueCount++;
+                totalDistributedShares += curatorShares[epoch][curatorOwner];
+            }
         }
```

**Why it stops the exploit.** One curator owns both vaults, and `curatorShares[3][curator]` is already the 1,000 bp total. The patched loop adds that 1,000 bp once, so `totalDistributedShares` is 2,000 + 2,000 + 2,000 + 1,000 = 7,000 bp. `claimUndistributedRewards` pays 3,000 of the 10,000 pool. The exploit then hits `require(totalShares == 8000, "shares")` and reverts, so the 1,000-token leftover never remains. On the original code the same claim paid 2,000 and left 1,000 stuck.

**Provenance.** Cyfrin recommended tracking unique curators and iterating them in `claimUndistributedRewards`. Suzaku shipped that approach in commit 8f4adaa (`_epochCurators` plus a claim-time loop over unique curators). The patch keeps the shipped unique-count rule and implements it inside this PoC's `Rewards.claimUndistributedRewards`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61233-incorrect-summation-of-curator-shares-in-claimundistributedr.sol](patch/src/test/61233-incorrect-summation-of-curator-shares-in-claimundistributedr.sol); [test/61233-incorrect-summation-of-curator-shares-in-claimundistributedr_patch.sol](test/61233-incorrect-summation-of-curator-shares-in-claimundistributedr_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_double_counts_curator_and_locks_rewards` (control, original code) | PASS: 8,000 bp sum, distributor paid 2,000, 1,000 locked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `shares`; Rewards holds 0, locked stays 0 |
| `test_patched_claimCountsCuratorOnceAndPaysShares` (honest claims) | PASS: 7,000 bp, distributor paid 3,000, then operator/vault/curator claims empty the contract |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `Rewards`. "Go to the fix" stops on the second vault, where `if (!seen)` skips adding the curator share again.

## How to reproduce

```bash
cd 61233-incorrect-summation-of-curator-shares-in-claimundistributedr_exp
forge test -vv
```

`test_exploit_double_counts_curator_and_locks_rewards` asserts an 8,000 bp sum, a 2,000 token distributor payment, and 1,000 tokens left behind. `test_control_curator_is_counted_once` asserts a 3,000 token payment and a zero balance. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61233-incorrect-summation-of-curator-shares-in-claimundistributedr.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-07-cyfrin-suzaku-core-v2.0.md
- Fix: https://github.com/suzaku-network/suzaku-core/pull/155/commits/8f4adaaca91402b1bde166f2d02c3ac9d72fc96c
