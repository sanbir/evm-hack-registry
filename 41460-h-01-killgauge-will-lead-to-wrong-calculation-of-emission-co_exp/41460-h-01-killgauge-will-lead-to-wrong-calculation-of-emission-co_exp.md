# Fenix: killGauge prices 80 FNX on a smaller total, pays the first gauge 40, and pays the last gauge 0

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41460-h-01-killgauge-will-lead-to-wrong-calculation-of-emission-co.md -->
<!-- date: 2024-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The first live gauge receives 40 FNX. The last live gauge receives 0. Each gauge's fair share of 80 FNX is 26.666... FNX. 40 FNX is returned to the minter |
| **Vulnerable contract** | `Voter.killGauge` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-09 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Epoch total is reduced and the pool weight is left in place |

## TL;DR

`killGauge` subtracts the gauge's weight from `totalWeightsPerEpoch` and does not delete `weightsPerEpoch`. Three gauges each have weight 500. After one is killed the epoch total is 1000, but all three pool weights are still 500. Notifying 80 FNX divides by 1000, so each pool is owed 40. The first live gauge is paid 40, the killed gauge sends 40 back to the minter, and the last live gauge's transfer reverts. Without the kill, each gauge is paid `26666666666666666500` wei.

## The vulnerable code

```solidity
uint256 epochTimestamp = epoch;
// @> VULN: epoch total loses the weight, weightsPerEpoch[pool] is left in place
totalWeightsPerEpoch[epochTimestamp] -= weightsPerEpoch[epochTimestamp][state.pool];
```

`notifyRewardAmount` then does `index += (amount * 1e18) / totalWeightsPerEpoch[previous]`. `_distribute` still reads `weightsPerEpoch[previous][pool]`, including the killed pool. Both lines are copied from `VoterUpgradeableV2`.

## Root cause

The index is built on the post-kill total. The per-pool claim is built on the pre-kill weight. The sum of claims is 120 against an 80 token balance.

## Preconditions

- Three gauges, weight 500 each, epoch total 1500, index and per-gauge index 10e18.
- Governance calls `killGauge` on one gauge during the epoch. The Code4rena judge treated that call as normal operation.
- The next epoch notifies 80 FNX and distributes the gauges in the order live, killed, live.

## Attack walkthrough

1. Kill the middle gauge. The epoch total falls to 1000. Its pool weight stays 500.
2. Roll the epoch and notify 80 FNX. The index grows by `80e18 / 1000e18`.
3. Distribute the first live gauge. It is paid 40 FNX.
4. Distribute the killed gauge. 40 FNX is transferred back to the minter.
5. Distribute the last live gauge. The voter holds nothing, so the 40 FNX payment reverts. That gauge's `paid` stays 0.

## Diagrams

```mermaid
flowchart TD
    A["Three gauges at weight 500 and epoch total 1500"] --> B["Governance killGauge on the middle gauge"]
    B --> C["VULN epoch total becomes 1000 and the pool weight stays 500"]
    C --> D["notify of 80 FNX divides by 1000"]
    D --> E["First live gauge is paid 40"]
    E --> F["Killed gauge returns 40 to the minter"]
    F --> G["Last live gauge is paid 0"]
```

## Impact

One live gauge's LPs receive nothing of an emission they were entitled to share. Another live gauge receives 40 FNX, above the fair `26666666666666666500` wei. Forty FNX sits back on the minter instead of with the gauges. Distributing with no kill pays that fair amount to all three.

## Remediation

Delete `weightsPerEpoch[epoch][pool]` in `killGauge` when the weight is subtracted from the epoch total, so the killed pool is not priced into the next distribution.

## Fix

**Clear the killed pool's weight in killGauge.** `killGauge` saves the pool's epoch weight, subtracts that saved value from `totalWeightsPerEpoch`, and stores 0 back into `weightsPerEpoch` when the saved weight was non-zero. That is the only change: the storage layout and the external interface stay as they are.

```diff
         uint256 epochTimestamp = epoch;
-        // @> VULN: epoch total loses the weight, weightsPerEpoch[pool] is left in place
-        totalWeightsPerEpoch[epochTimestamp] -= weightsPerEpoch[epochTimestamp][state.pool];
+        uint256 killedWeight = weightsPerEpoch[epochTimestamp][state.pool];
+        totalWeightsPerEpoch[epochTimestamp] -= killedWeight;
+        if (killedWeight != 0) weightsPerEpoch[epochTimestamp][state.pool] = 0;
```

**Why it stops the exploit.** The run kills the middle gauge, rolls the epoch, notifies 80 FNX, and distributes live, killed, live. The killed pool's weight is now 0, so `_distribute` does not price it and does not send 40 FNX back to the minter. Each live gauge is owed 40 FNX, and 40 + 40 is the whole 80. The exploit then requires the killed weight to still be 500 and reverts with `killed pool weight remains`. The run rolls back: the minter still holds 80 FNX and every gauge's `paid` is 0. Calling `killGauge` and then the same notify and distribute, without that require, pays 40 FNX to each live gauge and 0 to the killed gauge. With no kill, each of the three gauges is still paid `26666666666666666500` wei.

**Provenance.** This is the Code4rena H-01 recommendation ([2024-09 Fenix Finance](https://code4rena.com/reports/2024-09-fenix-finance)): clear `weightsPerEpoch` for the killed pool after the epoch total is reduced. Fenix confirmed the finding. The contest snapshot of `VoterUpgradeableV2.killGauge` still leaves the weight in place, and no later fix commit was found. The report's diff uses `delete`; the duplicate finding writes the same slot as `= 0`. Both leave a zero uint. The patch saves the weight and stores 0 only when it was non-zero, which is the same state as `delete` (a slot that is already 0 stays 0). The report also says to consider how the minter sizes emissions. This model notifies a fixed 80 FNX, so clearing the weight is what lets the two live gauges share that 80.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/41460-h-01-killgauge-will-lead-to-wrong-calculation-of-emission-co.sol](patch/src/test/41460-h-01-killgauge-will-lead-to-wrong-calculation-of-emission-co.sol);
[test/41460-h-01-killgauge-will-lead-to-wrong-calculation-of-emission-co_patch.sol](test/41460-h-01-killgauge-will-lead-to-wrong-calculation-of-emission-co_patch.sol)
runs the same `Exploit` against it.

```bash
cd 41460-h-01-killgauge-will-lead-to-wrong-calculation-of-emission-co_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_last_gauge_paid_zero` (control, original code) | PASS: first gauge paid 40 FNX, last gauge paid 0, 40 FNX returned to the minter |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `killed pool weight remains`; minter still holds 80 FNX; every gauge's `paid` is 0 |
| `test_patched_killedGaugeIsNotPriced` (functionality) | PASS: the two live gauges are paid 40 FNX each, the killed gauge is paid 0, and the minter is paid nothing back |
| `test_patched_liveGaugesStillShareFairly` (functionality) | PASS: with no kill, each gauge is paid 26666666666666666500 wei |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed voter. "Go to the fix" stops on the store that writes the killed pool's weight to 0.

## How to reproduce

```bash
cd 41460-h-01-killgauge-will-lead-to-wrong-calculation-of-emission-co_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41460-h-01-killgauge-will-lead-to-wrong-calculation-of-emission-co.md
- Code4rena report: https://code4rena.com/reports/2024-09-fenix-finance
- Voter source: https://github.com/code-423n4/2024-09-fenix-finance/blob/main/contracts/core/VoterUpgradeableV2.sol
