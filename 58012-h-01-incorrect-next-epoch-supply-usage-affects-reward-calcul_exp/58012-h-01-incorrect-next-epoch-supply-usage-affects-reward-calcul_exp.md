# KittenSwap — epoch rewards use the next epoch's supply, so the voter is paid 100 of 1000

> **Vulnerability classes:** vuln/logic/reward-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/58012-h-01-incorrect-next-epoch-supply-usage-affects-reward-calcul_exp.sol](test/58012-h-01-incorrect-next-epoch-supply-usage-affects-reward-calcul_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58012-h-01-incorrect-next-epoch-supply-usage-affects-reward-calcul.md -->
<!-- date: 2025-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the voter is paid **100** of a fair **1,000**; **900 KITTEN** stays in the bribe |
| **Protocol** | KittenSwap `ExternalBribe` |
| **Vulnerable code** | `getPriorSupplyIndex(_nextEpochStart + DURATION)` |
| **Bug class** | The index timestamp is the next epoch, not the one being paid |
| **Finding** | Pashov Audit Group — KittenSwap, 7 May 2025 · H-01 · id 58012 |
| **Report** | [KittenSwap-security-review_2025-05-07](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/58012-h-01-incorrect-next-epoch-supply-usage-affects-reward-calcul.md) |
| **Status** | The forked Velodrome line, reproduced with two supply checkpoints. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

The bribe loads the supply used for a finished epoch with `getPriorSupplyIndex(_nextEpochStart + DURATION)`. That timestamp is the first second of the next epoch. A checkpoint written on that boundary is included.

Supply during the epoch was **100**, and this voter held all of it, against a pot of **1,000 KITTEN**. The boundary checkpoint says **1,000**. The voter is paid `100 * 1000 / 1000 = 100`. The fair pay, using `DURATION - 1`, is **1,000**. **900 KITTEN** stays in the bribe.

Finding 58152 quotes this same assignment. It is not reproduced separately.

## The vulnerable code

```solidity
function _supplyAt(uint256 _nextEpochStart) internal view returns (uint256) {
    Prev memory _prev;
    // @> VULN: _nextEpochStart + DURATION is the next epoch, not the one being paid
    _prev._prevSupply = supplyCheckpoints[getPriorSupplyIndex(_nextEpochStart + DURATION)].supply;
    return _prev._prevSupply;
}
```

The report's fix is `_nextEpochStart + DURATION - 1`.

## Root cause

`getPriorSupplyIndex` returns the latest checkpoint whose timestamp is less than or equal to the argument. Passing the exact start of the next epoch makes a checkpoint written at that instant eligible. That checkpoint already includes deposits from the new epoch. The reward for the epoch that just ended is diluted by supply that was not present while it was earned.

## Preconditions

- Checkpoint 0 at the epoch start, supply 100.
- Checkpoint 1 exactly one duration later, supply 1,000.
- The voter's balance for the epoch is 100. The pot is 1,000 KITTEN.

## Attack walkthrough

1. Write the two supply checkpoints.
2. Mint 1,000 KITTEN to the bribe.
3. `getPriorSupplyIndex(epochStart + duration)` returns index 1.
4. `getReward` pays `100 * 1000 / 1000 = 100`.
5. The bribe still holds 900. The fair amount is 1,000.

Control: the index argument is `epochStart + duration - 1`. That stops on checkpoint 0. The voter receives 1,000 and the bribe is empty.

## Diagrams

```mermaid
flowchart TD
  A["Epoch supply checkpoint is 100"] --> B["Next epoch checkpoint is 1000"]
  B --> C["Index looks up epoch start plus duration"]
  C --> D["The lookup returns supply 1000"]
  D --> E["Voter is paid 100 of a 1000 pot"]
  E --> F["900 KITTEN stays in the bribe"]
```

## Impact

The voter who held the whole epoch supply is underpaid by **900 KITTEN**. The same index is used for every claim that crosses an epoch boundary where supply changed.

## Remediation

Pass `_nextEpochStart + DURATION - 1` to `getPriorSupplyIndex`.

## Fix

**Look up the epoch's supply at its last second, not at the next epoch's start.** `_supplyAt`
passes `_nextEpochStart + DURATION - 1` to `getPriorSupplyIndex`. That one argument is the only
change: the storage layout, the interface and `getPriorSupplyIndex` itself are as before.

```diff
     function _supplyAt(uint256 _nextEpochStart) internal view virtual returns (uint256) {
         Prev memory _prev;
-        // @> VULN: _nextEpochStart + DURATION is the next epoch, not the one being paid
-        _prev._prevSupply = supplyCheckpoints[getPriorSupplyIndex(_nextEpochStart + DURATION)].supply;
+        // FIX: look up the last second of the epoch being paid, before the next epoch starts
+        _prev._prevSupply = supplyCheckpoints[getPriorSupplyIndex(_nextEpochStart + DURATION - 1)].supply;
         return _prev._prevSupply;
     }
```

**Why it stops the exploit.** The underpayment comes from the checkpoint written at the first
second of the next epoch (supply 1,000) being used for the epoch that just ended. With the fix the
lookup timestamp is one second earlier, so it stops on the epoch's own checkpoint (supply 100) and
`earned` is `100 * 1,000 / 100 = 1,000`. The run's check that it was paid the short 100
(`require(paid == BUGGY_PAY)`) reverts with `paid 100` and the run is rolled back. Replaying the
same state on the patched bribe pays the voter the whole 1,000 KITTEN and leaves 0 in the bribe
(900 on the original code). Checkpoints inside the epoch, including one in its last second, still
count.

**Provenance.** Pashov Audit Group's recommendation (H-01): use `_nextEpochStart + DURATION - 1`.
The report gives no status or fix commit for this finding, and the KittenSwap repository it
reviewed is not public. Velodrome, whose V1 bribe the line comes from (Spearbit Velodrome review
5.1.1), fixed the same boundary in V2: `Reward.earned` reads
`supplyAt(_currTs + DURATION - 1)` in
[velodrome-finance/contracts](https://github.com/velodrome-finance/contracts/blob/main/contracts/rewards/Reward.sol).
The PoC's separate `ExternalBribeFixed` control contract is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58012-h-01-incorrect-next-epoch-supply-usage-affects-reward-calcul.sol](patch/src/test/58012-h-01-incorrect-next-epoch-supply-usage-affects-reward-calcul.sol);
[test/58012-h-01-incorrect-next-epoch-supply-usage-affects-reward-calcul_patch.sol](test/58012-h-01-incorrect-next-epoch-supply-usage-affects-reward-calcul_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_next_epoch_supply_underpays` (control, original code) | PASS: lookup hits checkpoint 1, voter paid 100, 900 KITTEN stays in the bribe |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `paid 100`; replaying the same state pays the voter 1,000 and leaves 0 in the bribe |
| `test_patched_supplyWithinEpochStillCounts` (functionality) | PASS: mid-epoch (200) and last-second (400) checkpoints count, pay 500 then 250; the boundary 1,000 checkpoint is excluded and prices the next epoch (100) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed bribe. "Go to the fix" stops on the supply lookup that now reads the
epoch's last second.

## Sources

- [AuditVault finding 58012](https://github.com/Auditware/AuditVault/blob/main/findings/58012-h-01-incorrect-next-epoch-supply-usage-affects-reward-calcul.md)
- [Pashov KittenSwap review, 7 May 2025](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md)
- The line is the unfixed Velodrome `ExternalBribe` bug cited in that review, section 5.1.1 of the Spearbit Velodrome review.

### Taxonomy

- `vuln/logic/reward-calculation` · `vuln/logic/incorrect-calculation`
