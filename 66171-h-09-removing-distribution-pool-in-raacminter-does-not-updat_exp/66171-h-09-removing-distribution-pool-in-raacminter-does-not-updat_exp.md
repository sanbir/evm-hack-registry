# Regnum Aurum: removing a distribution pool does not reduce totalWeight

> **Vulnerability classes:** `vuln/logic/incorrect-order-of-operations` · `vuln/logic/reward-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66171-h-09-removing-distribution-pool-in-raacminter-does-not-updat.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 50 of 100 minted RAAC stays in the minter. Pool A is paid 50 instead of 100 |
| **Vulnerable contract** | `RAACMinter.removeDistributionPool` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (calls the documented updater removal) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

`removeDistributionPool` deletes `poolInfo[pool]` and then subtracts `poolInfo[pool].weight`. The delete has already zeroed the weight, so `totalWeight` does not change. The next mint still divides by the old total. With A and B at weight 50, removing B leaves `totalWeight` at 100. A mint of 100 RAAC pays A 50. The other 50 never leaves the minter.

## The vulnerable code

```solidity
poolInfo[pool].exists = false;
if (fixedMode) {
    totalWeight = totalWeight - poolInfo[pool].weight;
    delete poolInfo[pool];
} else {
    delete poolInfo[pool];
    totalWeight = totalWeight - poolInfo[pool].weight; // @> VULN: the weight just deleted is zero
}
```

The review's fix reads the weight before the delete:

```diff
- delete poolInfo[pool];
  totalWeight = totalWeight - poolInfo[pool].weight;
+ delete poolInfo[pool];
```

## Root cause

`delete` on the struct clears `weight` and `exists`. The subtraction on the next line therefore loads 0. The removed pool's weight stays inside `totalWeight` and shrinks every later share. The pool is also left in `distributionPools`, so the mint loop still visits it and skips it because `exists` is false.

## Preconditions

- Two pools are registered at weight 50. `totalWeight` is 100.
- The updater removes pool B. That is the function's job, not an extra privilege.
- A later mint processes 100 RAAC that already sit on the minter.

## Attack walkthrough

1. The updater calls `removeDistributionPool` on B.
2. `exists` is cleared, then the struct is deleted.
3. `totalWeight` is reduced by 0 and stays 100.
4. `processMintedRewards(100 ether)` pays `100 * 50 / 100` to A.
5. 50 RAAC remains on the minter. `paid` is 50.
6. The control subtracts 50 before the delete. The same mint pays A 100 and leaves the minter empty.

## Diagrams

```mermaid
flowchart TD
    A["Pools A and B each have weight 50"] --> B["Updater removes B"]
    B --> C["VULN deletes poolInfo before the subtraction"]
    C --> D["totalWeight stays 100"]
    D --> E["A mint of 100 RAAC pays A 50"]
    E --> F["50 RAAC stays in the minter"]
    B --> G["Control subtracts the live weight first"]
    G --> H["totalWeight becomes 50 and A is paid 100"]
```

## Impact

Depositors of the surviving pool receive half of a mint that should have been entirely theirs. The other half is not distributed to any pool. Repeating the removal against a larger set leaves a matching fraction of every later mint undistributed.

## Fix

**Subtract the pool's weight from totalWeight before deleting poolInfo.** In
`removeDistributionPool` the `totalWeight` update now runs first and `delete poolInfo[pool]` runs
after it. That is the only change: the storage layout, the interface and the `fixedMode` control
branch are as before.

```diff
         } else {
-            delete poolInfo[pool]; // @> VULN: weight is cleared before it is subtracted from totalWeight
-            totalWeight = totalWeight - poolInfo[pool].weight;
+            totalWeight = totalWeight - poolInfo[pool].weight; // FIX: subtract the live weight before the delete
+            delete poolInfo[pool];
         }
     }
```

**Why it stops the exploit.** The harm is the stale denominator: after B is removed, `totalWeight`
stays 100 and a 100 RAAC mint pays A only 50. With the fix the subtraction reads B's weight of 50
while it is still stored, so `totalWeight` drops to 50. The run's check that the total stayed 100
(`require(minter.totalWeight() == 100, "weight stayed 100")`) reverts and the whole run is rolled
back. Replaying the same removal and the same 100 RAAC mint on the patched code pays pool A all
100 RAAC, pool B nothing, and leaves 0 in the minter (`paid` is 100).

**Provenance.** Pashov Audit Group's recommendation for H-09: move `delete poolInfo[pool]` below
the `totalWeight` update. We found no public fix commit for this finding: the later public RAAC
repository (GuardianOrg/RAAC-Core-Contracts-Bounty-Contest) carries the minter's tests and docs but
not its source, and the report linked under Sources is no longer on the master branch of
pashov/audits. The review also notes that the removed pool stays in `distributionPools`; that
only costs a skipped loop iteration and is not part of this patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66171-h-09-removing-distribution-pool-in-raacminter-does-not-updat.sol](patch/src/test/66171-h-09-removing-distribution-pool-in-raacminter-does-not-updat.sol);
[test/66171-h-09-removing-distribution-pool-in-raacminter-does-not-updat_patch.sol](test/66171-h-09-removing-distribution-pool-in-raacminter-does-not-updat_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_removed_weight_stays_in_total` (control, original code) | PASS: `totalWeight` stays 100, A is paid 50 RAAC, 50 RAAC stays in the minter |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `weight stayed 100`; replayed removal brings `totalWeight` to 50 and the 100 RAAC mint pays A 100, minter keeps 0 |
| `test_patched_removeKeepsWeightsConsistent` (functionality) | PASS: pools 50/30/20, removing the 30 leaves 70; a 70 RAAC mint pays 50 and 20 with nothing left; removing the rest gives 0; the `updater` and `PoolDoesNotExist` checks still revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed minter. "Go to the fix" stops on the subtraction that now runs before
the delete.

## How to reproduce

```bash
cd 66171-h-09-removing-distribution-pool-in-raacminter-does-not-updat_exp
forge test -vv
```

`test_exploit_removed_weight_stays_in_total` asserts `totalWeight` is 100, pool A received 50, and the minter still holds 50. `test_control_subtracts_weight_before_delete` asserts `totalWeight` is 50 and pool A receives 100.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66171-h-09-removing-distribution-pool-in-raacminter-does-not-updat.md
- Same report, duplicate ingestion 66350: https://github.com/Auditware/AuditVault/blob/main/findings/66350-h-09-removing-distribution-pool-in-raacminter-does-not-updat.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
