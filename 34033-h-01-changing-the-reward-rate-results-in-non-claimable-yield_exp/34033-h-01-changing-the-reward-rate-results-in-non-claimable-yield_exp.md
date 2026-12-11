# veTenet — changing the reward rate makes 500 tokens unclaimable

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/34033-h-01-changing-the-reward-rate-results-in-non-claimable-yield.md -->
<!-- date: 2023-12 -->

## Key info

| | |
|---|---|
| **Protocol** | veTenet RewardVault |
| **Finding** | Pashov Audit Group veTenet H-01, AuditVault 34033 |
| **Vulnerable code** | `RewardVault.setDailyRewardRate` |
| **Harm** | 500 tokens that had accrued for the validator are no longer claimable |
| **Chain** | local synthetic |

## TL;DR

`pending()` is `(today - lastReward) * dailyRewardRate`. `setDailyRewardRate` stores the new rate and then sets `lastReward` to today. Five days at 100 tokens per day, 500 tokens, disappear from `pending()`. The following `distributeRewards` pays 0. The validator's balance stays 0 and the 500 tokens sit in the vault. The control calls `distributeRewards` before the rate change and the validator receives the 500.

`lastReward` is initialized five days behind the block timestamp. Nothing in `run()` warps the clock.

## The vulnerable code

```solidity
function setDailyRewardRate(uint256 newRate) external {
    dailyRewardRate = newRate;
    // @> VULN: lastReward is moved to the current day, so already-accrued days drop out of pending()
    lastReward = block.timestamp / 1 days;
}
```

## Root cause

The rate setter moves the accrual cursor forward without settling the interval that cursor still covered. Distribution only pays `pending()`, so the skipped interval is never paid.

## Preconditions

`lastReward` is five days before the current day and `dailyRewardRate` is 100 tokens. The vault holds at least 500 tokens. The caller is the admin who is allowed to change the rate. The loss happens on the intended setter, not on a separate malicious role.

## Attack walkthrough

1. `pending()` returns 500 tokens.
2. `setDailyRewardRate(200)` writes the rate, then sets `lastReward` to today.
3. `pending()` returns 0.
4. `distributeRewards` transfers 0. `paid` stays 0. The validator balance stays 0. The vault still holds 500 tokens.

The control distributes first. The validator receives 500 tokens, and the later rate change has an empty pending window.

## Diagrams

```mermaid
flowchart TD
    A["Five days accrued at 100 tokens per day"] --> B["pending is 500 tokens"]
    B --> C["setDailyRewardRate writes the new rate"]
    C --> D["lastReward is set to today"]
    D --> E["pending is 0"]
    E --> F["distributeRewards pays the validator 0"]
```

## Impact

Validators lose 500 tokens of yield that was already accrued. The tokens remain in the vault but no later call includes those five days. Distributing before the cursor moves pays the 500.

## Remediation

Call `distributeRewards` before updating `lastReward`, and only when `lastReward` has already been set.

## Fix

**Distribute the accrued rewards before the rate change moves lastReward.** `setDailyRewardRate`
now starts with a call to `distributeRewards()`, so the days accrued at the old rate are paid
before the new rate is stored and `lastReward` moves to today. `distributeRewards` changes from
`external` to `public` so the setter can call it. The storage layout and the external interface
are unchanged.

```diff
     function setDailyRewardRate(uint256 newRate) external {
+        distributeRewards(); // FIX: pay the days accrued at the old rate before the cursor moves
         dailyRewardRate = newRate;
-        // @> VULN: lastReward is moved to the current day, so already-accrued days drop out of pending()
         lastReward = block.timestamp / 1 days;
     }
 
-    function distributeRewards() external {
+    function distributeRewards() public {
         uint256 reward = pending();
         lastReward = block.timestamp / 1 days;
         paid += reward;
```

**Why it stops the exploit.** The loss comes from `lastReward` jumping to today while five days
at 100 tokens per day are still unpaid. With the fix, the rate change first pays those 500 tokens
to the validator at the old rate (`paid` becomes 500), and only then moves the cursor. The later
`distributeRewards` has nothing left to pay and nothing was skipped. The run's check that nothing
was paid (`require(vault.paid() == 0)`) reverts with `paid`. Replaying the same rate change on the
patched vault, the validator holds 500 tokens and the vault holds 0.

**Provenance.** Pashov's veTenet review
([H-01](https://github.com/pashov/audits/blob/master/solo/md/veTenet-security-review.md))
recommends calling `distributeRewards` before `lastReward` is updated, only when `lastReward` has
already been set. The review lists a fixes commit in `tenet-org/veTenet-contracts`, but that
repository is not public, so the shipped code could not be checked. The patch leaves out the
"already set" guard: this PoC's vault always sets `lastReward` in its constructor, to `day - 5`,
which is 0 for a vault deployed on day 5. A `lastReward != 0` guard would skip the settlement
exactly in that case and keep the bug.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/34033-h-01-changing-the-reward-rate-results-in-non-claimable-yield.sol](patch/src/test/34033-h-01-changing-the-reward-rate-results-in-non-claimable-yield.sol);
[test/34033-h-01-changing-the-reward-rate-results-in-non-claimable-yield_patch.sol](test/34033-h-01-changing-the-reward-rate-results-in-non-claimable-yield_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attack` (control, original code) | PASS: `pending()` 500 tokens before the rate change, 0 after; validator receives 0; 500 tokens stay in the vault |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `paid`; the same rate change pays the validator 500 tokens, `paid` 500, vault 0, nothing pending |
| `test_patched_rateChangeSettlesAtOldRate` (functionality) | PASS: 5 old days paid at 100 per day (500), a same-day second change pays nothing, 3 later days at 300 per day (900), total paid 1400 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops where the rate change enters
`distributeRewards()` and pays the 500 accrued tokens before the cursor moves.

## How to reproduce

```bash
cd 34033-h-01-changing-the-reward-rate-results-in-non-claimable-yield_exp
forge test -vv
```

## Sources

- AuditVault finding 34033
- https://github.com/solodit/solodit_content/blob/main/reports/Pashov%20Audit%20Group/2023-12-01-veTenet.md
