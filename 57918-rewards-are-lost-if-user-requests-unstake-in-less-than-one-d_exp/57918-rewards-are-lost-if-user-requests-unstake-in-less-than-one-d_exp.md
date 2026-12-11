# DIA — a 12-hour stake is paid zero because the reward counts only full days

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/arithmetic/precision-loss

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57918-rewards-are-lost-if-user-requests-unstake-in-less-than-one-d_exp.sol](test/57918-rewards-are-lost-if-user-requests-unstake-in-less-than-one-d_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57918-rewards-are-lost-if-user-requests-unstake-in-less-than-one-d.md -->
<!-- date: 2025-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a 12-hour window pays **0** instead of **50 WDIA** |
| **Protocol** | DIA `DIAWhitelistedStaking` |
| **Vulnerable code** | `passedDays = passedSeconds / (24 * 60 * 60)` |
| **Bug class** | A partial day is floored to zero and the reward is dropped |
| **Finding** | MixBytes — DIA Lumina Staking, June 2025 · id 57918 |
| **Report** | [Lumina Staking](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#1-rewards-are-lost-if-user-requests-unstake-in-less-than-one-day) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57918-rewards-are-lost-if-user-requests-unstake-in-less-than-one-d.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`getRewardForStakingStore` counts only full days. A stake whose stored window is **12 hours** has `passedDays = 43200 / 86400 = 0`, so the reward is 0.

At 100 bps per day on a 10,000 principal, those 12 hours are **50 WDIA**. The 50 is delivered to the contract as the reward for that window and the claim transfers none of it. The user receives nothing.

The 12 hours are two stored timestamps, `1` and `1 + 12 hours`. `run()` does not warp.

## The vulnerable code

```solidity
uint256 passedSeconds = currentStore.unstakingRequestTime - currentStore.stakingStartTime;
// @> VULN: passedDays = passedSeconds / (24 * 60 * 60) drops a partial day
uint256 passedDays = passedSeconds / (24 * 60 * 60);
return (rewardRatePerDay * passedDays * currentStore.principal) / 10000;
```

That division is the line the report quotes.

## Root cause

The reward is linear in whole days and silent on the remainder. Any unstake requested before the first full day, or in the leftover hours after the last full day, is paid as if that time did not happen.

## Preconditions

- Rate is 100 and principal is 10,000, so one full day is 100 WDIA and 12 hours is 50.
- The stored unstake request is 12 hours after the stored start.

## Attack walkthrough

1. Open the stake with a 12-hour stored window.
2. Quote the reward. The quote is 0.
3. Move 50 WDIA into the contract. That is the half-day reward.
4. Unstake. The transfer amount is the quote, so nothing is sent.
5. The contract still holds 50. The user holds 0.

Control: the same function multiplies by `passedSeconds` and divides by `1 days * 10000`. The claim pays 50 and the contract balance is 0.

## Diagrams

```mermaid
flowchart TD
  A["Stored window is 12 hours"] --> B["passedDays floors to 0"]
  B --> C["Reward formula returns 0"]
  C --> D["Unstake transfers nothing"]
  D --> E["50 WDIA stays in the contract"]
```

## Impact

The staker loses **50 WDIA** that the rate and the elapsed seconds had already earned. The same floor applies to any request made with less than 24 hours on the clock. The client called full-day rounding intentional. The numbers here are the loss against the seconds-based accrual the report asks for.

## Remediation

Accrue by the second, `rate * passedSeconds * principal / (1 days * 10000)`, or reject `requestUnstake` until a full day has elapsed so the zero result cannot be a surprise.

## Fix

**Accrue the staking reward by the second instead of by whole days.** `getRewardForStakingStore`
multiplies the rate, the elapsed seconds and the principal, then divides by one day and the basis
points in a single step, so a partial day is paid pro rata instead of being floored to zero first.
Nothing else changes: the storage layout, the interface and `unstake` are as before, and a window
of whole days pays exactly what it paid before.

```diff
     function getRewardForStakingStore(uint256 stakingStoreIndex) public view virtual returns (uint256) {
         StakingStore storage currentStore = stakingStores[stakingStoreIndex];
         uint256 passedSeconds = currentStore.unstakingRequestTime - currentStore.stakingStartTime;
-        // @> VULN: passedDays = passedSeconds / (24 * 60 * 60) drops a partial day
-        uint256 passedDays = passedSeconds / (24 * 60 * 60);
-        return (rewardRatePerDay * passedDays * currentStore.principal) / 10000;
+        // FIX: accrue by the second, so a partial day earns its pro-rata share instead of 0
+        uint256 scaledReward = rewardRatePerDay * passedSeconds * currentStore.principal;
+        return scaledReward / (24 * 60 * 60 * 10000);
     }
```

**Why it stops the exploit.** The loss comes from `passedDays = 43200 / 86400 = 0`, which zeroes the
reward before the principal is applied. With the fix the 12-hour window is
`100 * 43200 * 10,000e18 / (86400 * 10000)` = 50 WDIA, so the quote is 50 and `unstake` pays the 50
WDIA that were delivered for that window. The run's own check that the quote is 0 then reverts with
`12 hours quotes 0` and the run is rolled back: the staking contract is left holding 0 WDIA instead
of the stranded 50. Run outside the PoC's checks, the same steps pay the staker 50 WDIA and leave
the contract at 0.

**Provenance.** MixBytes' recommendation (High 1): account for the seconds passed since the stake
started, not only whole days, or, if the day floor is kept, make `requestUnstake` impossible before
one full day. The report marks the finding Acknowledged: DIA replied that rewards are only paid out
after full days, and no fix commit is listed for it. The patch implements the per-second
recommendation; multiplying before dividing keeps whole-day results bit-for-bit identical.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57918-rewards-are-lost-if-user-requests-unstake-in-less-than-one-d.sol](patch/src/test/57918-rewards-are-lost-if-user-requests-unstake-in-less-than-one-d.sol);
[test/57918-rewards-are-lost-if-user-requests-unstake-in-less-than-one-d_patch.sol](test/57918-rewards-are-lost-if-user-requests-unstake-in-less-than-one-d_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_twelve_hours_pays_zero` (control, original code) | PASS: quote 0, paid 0, 50 WDIA left in the contract |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `12 hours quotes 0`; contract holds 0 WDIA; the same steps without the checks quote 50 and pay the staker 50 |
| `test_patched_wholeDaysUnchangedAndPartialDaysPaid` (functionality) | PASS: 1 day 100, 2 days 200 (as before), 1.5 days 150, 6 hours 25, 0 seconds 0; a 1.5-day unstake pays 150 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed staking contract. "Go to the fix" stops on the line that now computes
the reward from the seconds.

## Sources

- [AuditVault finding 57918](https://github.com/Auditware/AuditVault/blob/main/findings/57918-rewards-are-lost-if-user-requests-unstake-in-less-than-one-d.md)
- [MixBytes DIA Lumina Staking, June 2025](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#1-rewards-are-lost-if-user-requests-unstake-in-less-than-one-day)
- [DIAWhitelistedStaking.sol at 50b70919](https://github.com/diadata-org/lumina-staking/blob/50b709199461ae48e3186d5a04cd22eff39ebcf5/contracts/DIAWhitelistedStaking.sol)

### Taxonomy

- `vuln/logic/reward-calculation` · `vuln/arithmetic/precision-loss`
