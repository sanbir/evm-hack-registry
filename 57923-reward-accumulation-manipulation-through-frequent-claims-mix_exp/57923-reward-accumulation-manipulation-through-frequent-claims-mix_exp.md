# DIA Lumina: a claim floors the partial day and moves the clock

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/arithmetic/precision-loss · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57923-reward-accumulation-manipulation-through-frequent-claims-mix.md -->
<!-- date: 2025-06 -->

## Key info

| | |
|---|---|
| **Protocol** | DIA Lumina staking |
| **Finding** | MixBytes, AuditVault 57923 |
| **Vulnerable code** | `Staking._updateRewardAccumulator` |
| **Harm** | A stake open for 1.5 days is paid 100. The fair accrual is 150. The second claim in the same block pays 0. The burned amount is 50 |
| **Chain** | local synthetic |

## TL;DR

`daysElapsed` is `(block.timestamp - rewardLastUpdateTime) / 1 days`. A gap of 1 day and 12 hours floors to 1, so the accumulator adds one daily rate of 100. The function then sets `rewardLastUpdateTime = block.timestamp`, which deletes the 12 hours. A second claim sees a gap of 0 and pays 0. The recommended precision formula, `timeElapsed = gap * 1e18 / 1 days`, pays 150 for the same gap. The control pays that 150.

## The vulnerable code

```solidity
uint256 daysElapsed = (block.timestamp - rewardLastUpdateTime) / SECONDS_IN_A_DAY;
daysElapsedStored = daysElapsed;
rewardAccumulator += RATE * daysElapsed;
// @> VULN: the clock jumps to now even when the division dropped a partial day
this.commitClock(block.timestamp);
```

`commitClock` writes `rewardLastUpdateTime = nextClock` with `nextClock` equal to `block.timestamp`.

The fix advances the clock by `SECONDS_IN_A_DAY * daysElapsed` only, or scales the elapsed time by `1e18` before dividing.

## Root cause

Integer division drops every fraction of a day, and the clock is still moved to the current timestamp. The dropped fraction is not waiting in the gap for the next claim. Calling claim often, including twice at the same timestamp after a fractional day, keeps the floored total and never restores the remainder.

## Preconditions

The daily rate is 100 ether per 10000 of principal, and the stake's principal is 10000. The reward clock is `block.timestamp` minus 1 day and 12 hours. That gap is computed inside `run()`. `run()` does not warp. The staking contract holds 150 ether so the fair amount is funded. The Foundry test warps once before `run()`, to the same effect as the playground's fixed block timestamp.

## Attack walkthrough

1. The stake is opened with snapshot 0 and a clock 1.5 days behind the block.
2. The first claim floors the gap to 1 day, adds 100 to the accumulator, and sets the clock to now.
3. The staker is paid `100 * 10000 / 10000 = 100`.
4. `fairReward` uses the unfloored gap and returns 150.
5. The second claim divides a zero gap, adds nothing, and pays 0.
6. The staker's balance is 100. `burned` is 50.

The control multiplies the 1.5 day gap by the rate with 1e18 precision and transfers 150.

## Diagrams

```mermaid
flowchart TD
    A["Reward clock is 1.5 days behind the block"] --> B["daysElapsed divides by 1 day and floors to 1"]
    B --> C["VULN: rewardLastUpdateTime is set to now"]
    C --> D["First claim pays 100"]
    D --> E["Second claim sees 0 days and pays 0"]
    E --> F["Fair precision accrual is 150"]
    F --> G["50 is burned, and the control pays 150"]
```

## Impact

The staker receives 100 for 1.5 days of a 100-per-day rate. The other 50 never accrues, because the clock no longer covers it. Repeating the claim does not recover it. Every stake that shares this accumulator loses the same floored remainder.

## Fix

**Advance the reward clock only by the whole days that were paid.** `_updateRewardAccumulator()`
now moves `rewardLastUpdateTime` forward by `SECONDS_IN_A_DAY * daysElapsed` instead of setting
it to `block.timestamp`. The accrual is unchanged, and so are the storage layout and the interface.
This is the fix DIA shipped ([`DIAWhitelistedStaking._updateRewardAccumulator` at commit 71d6ba3](https://github.com/diadata-org/lumina-staking/blob/71d6ba3654acd85407c3f83bfeae88f73b38f0a7/contracts/DIAWhitelistedStaking.sol#L354-L363)).

```diff
         uint256 daysElapsed = (block.timestamp - rewardLastUpdateTime) / SECONDS_IN_A_DAY;
         daysElapsedStored = daysElapsed;
         rewardAccumulator += RATE * daysElapsed;
-        // @> VULN: the clock jumps to now even when the division dropped a partial day
-        this.commitClock(block.timestamp);
-        // FIX: rewardLastUpdateTime += SECONDS_IN_A_DAY * daysElapsed
+        // FIX: advance the clock only by the whole days just paid; the partial day stays in the gap
+        this.commitClock(rewardLastUpdateTime + SECONDS_IN_A_DAY * daysElapsed);
+        // DIA's shipped fix: rewardLastUpdateTime += SECONDS_IN_A_DAY * daysElapsed
     }
 
     function commitClock(uint256 nextClock) external {
         require(msg.sender == address(this), "self");
-        // @> VULN: the clock jumps to now even when the division dropped a partial day
+        // stores the clock computed by _updateRewardAccumulator (last update + whole days paid)
         rewardLastUpdateTime = nextClock;
     }
```

**Why it stops the exploit.** The attack relies on the clock moving to `now` after the division
dropped 12 hours. With the fix, the first claim still pays 100 for the one completed day, but the
clock stops at `lastUpdate + 1 day`, 12 hours behind the block. The immediate second claim still
pays 0, and it leaves the clock where it is. The half day stays in the gap, and 50 of the funded
150 stays in the contract. Twelve hours later the next claim pays 100, so two days of staking pay
the fair 200. On the original code that claim pays 0 and the staker keeps 100. Claims every
13 hours, the griefing in the finding, now pay every full day: 400 over 4 days and 8 hours. Before
the fix they paid 0. `run()` itself completes on both versions. Its checks only look at the
amounts paid at one timestamp, and its `burned` counter compares with `fairReward()` at that
instant, so it still reads 50 although nothing is lost.

**Provenance.** MixBytes first recommended 1e18-precision accrual, which is the PoC's
`StakingFixed` control. DIA kept full-day increments and first skipped the update when less than a
day had passed. MixBytes then showed that a claim every 1.999 days still loses up to half the
rewards, and DIA replaced `rewardLastUpdateTime = block.timestamp` with
`rewardLastUpdateTime += SECONDS_IN_A_DAY * daysElapsed`. The report marks the finding fixed in
commit `71d6ba3`. The patch applies that line through the PoC's existing `commitClock`. DIA's
function also wraps the update in `if (daysElapsed > 0)`. With a whole-day advance that guard
changes nothing, because a 0-day update writes the same clock back, so the patch leaves it out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57923-reward-accumulation-manipulation-through-frequent-claims-mix.sol](patch/src/test/57923-reward-accumulation-manipulation-through-frequent-claims-mix.sol).
[test/57923-reward-accumulation-manipulation-through-frequent-claims-mix_patch.sol](test/57923-reward-accumulation-manipulation-through-frequent-claims-mix_patch.sol)
runs the same `Exploit` against it, with the original contracts imported under aliases as the control.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_floorsTheHalfDayAndSecondClaimPaysZero` (the PoC's own test, original code) | PASS: first claim 100, second 0, fair 150, burned 50 |
| `test_vulnerable_halfDayIsNeverPaid` (control, original code) | PASS: clock jumps to `now`; 12 hours later the claim pays 0, so the staker holds 100 of the fair 200 |
| `test_vulnerable_frequentClaimsFreezeRewards` (control, original code) | PASS: 8 claims 13 hours apart pay 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: first claim 100, clock 12 hours behind the block, 50 left in the contract; 12 hours later the claim pays 100, 200 in total = `fairReward()` |
| `test_patched_frequentClaimsStillPayEveryFullDay` (functionality) | PASS: 8 claims 13 hours apart pay 400 over 4 days and 8 hours; the fifth day pays 100 once it completes |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. The run looks the same at its one timestamp, with 100
paid and 0 on the second claim. "Go to the fix" stops on the clock update, which now keeps the
dropped 12 hours instead of erasing them.

## How to reproduce

```bash
cd 57923-reward-accumulation-manipulation-through-frequent-claims-mix_exp
forge test -vv
```

`run()` does not warp. The control test pays 150.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57923-reward-accumulation-manipulation-through-frequent-claims-mix.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md
- Reviewed tree: https://github.com/diadata-org/lumina-staking/blob/50b709199461ae48e3186d5a04cd22eff39ebcf5/contracts/DIAWhitelistedStaking.sol
