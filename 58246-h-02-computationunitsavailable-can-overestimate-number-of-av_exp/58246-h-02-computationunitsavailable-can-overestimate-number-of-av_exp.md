# Subsquid reports 50 computation units for a stake that only bought 10, and a 40-unit job releases 40 reward

> **Vulnerability classes:** vuln/logic/incorrect-calculation · vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58246-h-02-computationunitsavailable-can-overestimate-number-of-av.md -->
<!-- date: 2024-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 40 reward tokens released for a job the real 10 units cannot cover. Reported available units are 50 |
| **Vulnerable contract** | `Gateway.computationUnitsAvailable` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Epoch divided by a shorter-than-epoch lock |

## TL;DR

A gateway stakes for 10 computation units with a lock of 1 block. `epochLength` is 5, so `computationUnitsAvailable` returns `10 * 5 / 1 = 50`. A job of 40 units is accepted and 40 reward tokens are minted. The stake only bought 10 units, so that job should revert. The control caps the job at the real 10 and the 40-unit call reverts, releasing no reward.

## The vulnerable code

```solidity
// @> VULN: duration shorter than an epoch inflates units. 10 * 5 / 1 = 50.
total = (computationUnits * EPOCH) / (lockEnd - lockStart);
```

The report's own log is the same pair of numbers: stake compute units 10, available compute units 50.

## Root cause

`computationUnits` is the total bought for the whole lock. Dividing the epoch length by a lock shorter than one epoch multiplies that total instead of spreading it. Nothing in `stake` requires `duration >= epochLength`.

## Attack walkthrough

1. Stake 10 units for 1 block. The lock covers the current block, so no time jump is required.
2. Available units read 50. The real count is 10.
3. `acceptJob(40)` passes `50 >= 40` and mints 40 reward tokens.
4. The control uses `computationUnits` (10). `acceptJob(40)` reverts. Accepted units stay 0.

## Diagrams

```mermaid
flowchart TD
    A["Stake 10 units for 1 block"] --> B["epochLength 5 divided by duration 1"]
    B --> C["Available units reported as 50"]
    C --> D["Job of 40 units is accepted"]
    D --> E["40 reward tokens are minted"]
    E --> F["Control caps at 10 and the job reverts"]
```

## Impact

Workers are allocated 40 units of compute and paid 40 reward tokens. The stake only entitled the gateway to 10 units. The extra 40 reward is released and the operator can unstake the underlying tokens once the 1-block lock ends.

## Fix

**Cap a stake of one epoch or less at the units it bought.** `computationUnitsAvailable` returns
the stake's own `computationUnits` when `lockEnd - lockStart <= EPOCH`; longer locks keep the
per-epoch formula `computationUnits * EPOCH / duration`. `stake`, the storage layout and the
interface are unchanged. This is the branch Subsquid shipped in `GatewayRegistry` in the
fixes-review commit listed in the report
([4bcd8ee, GatewayRegistry.sol L189-L193](https://github.com/subsquid/subsquid-network-contracts/blob/4bcd8ee2f8de17d0877bba876574309fcaf227e1/packages/contracts/src/GatewayRegistry.sol#L189-L193)).

```diff
     function computationUnitsAvailable() public view returns (uint256 total) {
         if (lockStart <= block.number && lockEnd > block.number) {
-            // @> VULN: duration shorter than an epoch inflates units. 10 * 5 / 1 = 50.
-            total = (computationUnits * EPOCH) / (lockEnd - lockStart);
+            // FIX: a lock of one epoch or less makes its whole stake available, never more.
+            if (lockEnd - lockStart <= EPOCH) {
+                total = computationUnits;
+            } else {
+                total = (computationUnits * EPOCH) / (lockEnd - lockStart);
+            }
         }
     }
```

**Why it stops the exploit.** The attack relies on the 1-block lock turning `EPOCH / duration`
into a x5 multiplier. With the fix, a lock of 1 block is not longer than the 5-block epoch, so the
available count is the 10 units the stake bought, not 50. `acceptJob(40)` then fails
`require(cap >= units)` with `no units`: no job is accepted and the exploit receives 0 reward
instead of 40e18. Stakes longer than an epoch are priced exactly as before.

**Provenance.** Pashov's recommendation was a minimum staking duration of one epoch. Subsquid
fixed it in `computationUnitsAvailable` instead, so a short stake contributes its full
`computationUnits` rather than being rejected at `stake` time. The patch applies that shipped
branch to the PoC's single-stake `Gateway`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58246-h-02-computationunitsavailable-can-overestimate-number-of-av.sol](patch/src/test/58246-h-02-computationunitsavailable-can-overestimate-number-of-av.sol);
[test/58246-h-02-computationunitsavailable-can-overestimate-number-of-av_patch.sol](test/58246-h-02-computationunitsavailable-can-overestimate-number-of-av_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_inflated_units_release_reward` (control, original code) | PASS: real units 10, reported 50, 40e18 reward minted |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no units`; 0 reward minted, no job accepted; the 1-block stake reads as 10 |
| `test_patched_stakeUnitsStillUsable` (functionality) | PASS: a 1-block stake pays a 10-unit job; a one-epoch lock reads 10; a two-epoch lock reads 5, rejects 6 and pays 5 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed gateway. "Go to the fix" stops on the line that returns the stake's
own 10 units as the cap for the 40-unit job.

## PoC

```bash
cd 58246-h-02-computationunitsavailable-can-overestimate-number-of-av_exp
forge test -vv
```

`test_exploit_inflated_units_release_reward` asserts real units 10, available 50, reward 40e18, and that the control job reverted.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58246-h-02-computationunitsavailable-can-overestimate-number-of-av.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Subsquid-security-review.md
- Reviewed source: https://github.com/subsquid/subsquid-network-contracts/tree/3545236f5b34076820fe747eb607a16d8b664a08
