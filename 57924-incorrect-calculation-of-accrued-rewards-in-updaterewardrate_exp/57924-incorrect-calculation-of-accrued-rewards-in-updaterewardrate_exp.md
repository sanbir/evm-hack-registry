# DIA — updateRewardRatePerDay accrues 20 where the old rate accrued 100000

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/arithmetic/precision-loss

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57924-incorrect-calculation-of-accrued-rewards-in-updaterewardrate_exp.sol](test/57924-incorrect-calculation-of-accrued-rewards-in-updaterewardrate_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57924-incorrect-calculation-of-accrued-rewards-in-updaterewardrate.md -->
<!-- date: 2025-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a 10,000 principal is paid **20 WDIA** instead of **100,000** |
| **Protocol** | DIA `DIARewardsDistribution` |
| **Vulnerable code** | `rewardsAccrued = (rewardRatePerDay * daysElapsed) / 10000` |
| **Bug class** | Accrual uses the new rate and divides by 10,000 too early |
| **Finding** | MixBytes — DIA Lumina Staking, June 2025 · id 57924 |
| **Report** | [Lumina Staking](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#7-incorrect-calculation-of-accrued-rewards-in-updaterewardrateperday) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57924-incorrect-calculation-of-accrued-rewards-in-updaterewardrate.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`updateRewardRatePerDay` stores the new rate, then accrues the elapsed days with that new rate, and divides by 10,000. The claim divides by 10,000 again.

Here **100 days** already elapsed at rate **1,000**. The fair accumulator delta is `1000 * 100 = 100000`. The function sets the rate to **2,000** first, then adds `(2000 * 100) / 10000 = 20`. A 10,000 principal is paid `20 * 10000 ether / 10000 = 20 ether`. **99,980 WDIA** stays in the distributor.

`rewardLastUpdateTime` is set 100 days before this block in the constructor. `run()` does not warp. The replay block is timestamp 8,640,001.

## The vulnerable code

```solidity
rewardRatePerDay = newRewardRate;
uint256 daysElapsed = (block.timestamp - rewardLastUpdateTime) / SECONDS_IN_A_DAY;
// @> VULN: rewardsAccrued = (rewardRatePerDay * daysElapsed) / 10000 uses the new rate and divides twice
uint256 rewardsAccrued = (rewardRatePerDay * daysElapsed) / 10000;
rewardAccumulator += rewardsAccrued;
```

The claim then does `stakerReward = (stakerDelta * principal) / 10000`, which is the second division the report describes.

## Root cause

Two mistakes stack. The elapsed period is priced at the rate that was not in force, and the per-day index is scaled down by 10,000 before a second 10,000 scale is applied at claim time. For any realistic rate the first division collapses the index.

## Preconditions

- 100 days separate `rewardLastUpdateTime` from this block.
- The rate in force was 1,000. The update sets 2,000.
- The staker's index is 0 and the principal is 10,000 ether.
- The distributor holds 100,000 WDIA.

## Attack walkthrough

1. Call `updateRewardRatePerDay(2000)`.
2. The accumulator becomes 20.
3. Claim. The user receives 20 WDIA.
4. The distributor still holds 99,980.

Control: accrue `oldRewardRate * daysElapsed` with no extra division, then set the new rate. The claim pays 100,000 and the distributor balance is 0.

## Diagrams

```mermaid
flowchart TD
  A["100 days at rate 1000"] --> B["Rate is overwritten with 2000"]
  B --> C["Accrue 2000 times 100 divided by 10000"]
  C --> D["Index becomes 20"]
  D --> E["Claim pays 20 and 99980 stays"]
```

## Impact

The staker is underpaid by **99,980 WDIA** on a single 10,000 principal. Every stake whose index was last updated before this call shares the same collapsed delta. The reward tokens remain in the distributor instead of being paid.

## Remediation

Accrue with `oldRewardRate * daysElapsed` before writing `rewardRatePerDay`, and do not divide the accumulator by 10,000. Leave that scale to the claim, which already divides by 10,000.

## Fix

**Accrue the elapsed days at the old rate, without dividing by 10000.** `updateRewardRatePerDay`
caches the rate that was in force before writing the new one, and adds `oldRewardRate * daysElapsed`
to `rewardAccumulator`. The 10000 scale is left to the claim, which divides once. Nothing else
changes: the storage layout, the interface and `claim()` are as before, and every line keeps its number.

```diff
     function updateRewardRatePerDay(uint256 newRewardRate) external {
         require(msg.sender == owner, "owner");
+        uint256 oldRewardRate = rewardRatePerDay;
         rewardRatePerDay = newRewardRate;
         uint256 daysElapsed = (block.timestamp - rewardLastUpdateTime) / SECONDS_IN_A_DAY;
-        // @> VULN: rewardsAccrued = (rewardRatePerDay * daysElapsed) / 10000 uses the new rate and divides twice
-        uint256 rewardsAccrued = (rewardRatePerDay * daysElapsed) / 10000;
+        uint256 rewardsAccrued = (oldRewardRate * daysElapsed); // FIX: the rate in force over the elapsed days, no / 10000 (the claim divides once)
         rewardAccumulator += rewardsAccrued;
         rewardLastUpdateTime = block.timestamp;
     }
```

**Why it stops the exploit.** The harm is the collapsed accrual: 100 days at rate 1000 booked as
`(2000 * 100) / 10000 = 20`, so a 10,000 principal is paid 20 WDIA and 99,980 stays in the
distributor. With the fix the update adds `1000 * 100 = 100000` and the claim pays
`100000 * 10000 ether / 10000 = 100000 ether`. The run's check that the accumulator is the buggy 20
(`require(accrued == 20)`) reverts with `accumulator is 20` and the run is rolled back. Repeating the
same update and claim on the patched distributor pays the staker the full 100,000 WDIA and leaves 0 behind.

**Provenance.** This is the fix DIA shipped:
[lumina-staking commit 9a71822](https://github.com/diadata-org/lumina-staking/commit/9a7182203acd3bff74bbd616fbf5683683bb6fe5)
("fix: high#7") changes the accrual to `(oldRewardRate * daysElapsed)`, exactly the MixBytes
recommendation (use `oldRewardRate`, drop the division by 10000). The real contract already cached
`oldRewardRate` before writing the new rate; this synthetic contract did not, so the patch adds that
line in place of the VULN comment. DIA's later change of `rewardLastUpdateTime` to
`+= SECONDS_IN_A_DAY * daysElapsed` (commit d7b4b99) fixes a different finding and is not included.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57924-incorrect-calculation-of-accrued-rewards-in-updaterewardrate.sol](patch/src/test/57924-incorrect-calculation-of-accrued-rewards-in-updaterewardrate.sol);
[test/57924-incorrect-calculation-of-accrued-rewards-in-updaterewardrate_patch.sol](test/57924-incorrect-calculation-of-accrued-rewards-in-updaterewardrate_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_rate_update_accrues_20_instead_of_100000` (control, original code) | PASS: accumulator 20, staker paid 20 WDIA, 99,980 WDIA stays |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `accumulator is 20`; the same update then accrues 100000 and the claim pays 100,000 WDIA, distributor left with 0 |
| `test_patched_eachPeriodAccruesAtItsOwnRate` (functionality) | PASS: 100 days at 1000 then 50 days at 2000 accrue 100000 each; two claims pay 200,000 WDIA in total, a third pays 0; non-owners still cannot set the rate |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed distributor. "Go to the fix" stops on the accrual line, which now adds
`oldRewardRate * daysElapsed` = 100000.

## Sources

- [AuditVault finding 57924](https://github.com/Auditware/AuditVault/blob/main/findings/57924-incorrect-calculation-of-accrued-rewards-in-updaterewardrate.md)
- [MixBytes DIA Lumina Staking, June 2025](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#7-incorrect-calculation-of-accrued-rewards-in-updaterewardrateperday)
- [DIARewardsDistribution.sol at dfd0bb6](https://github.com/diadata-org/lumina-staking/blob/dfd0bb6dc60735ed6983ee2aa4b10c7fac875ff6/contracts/DIARewardsDistribution.sol)

### Taxonomy

- `vuln/logic/reward-calculation` · `vuln/arithmetic/precision-loss`
