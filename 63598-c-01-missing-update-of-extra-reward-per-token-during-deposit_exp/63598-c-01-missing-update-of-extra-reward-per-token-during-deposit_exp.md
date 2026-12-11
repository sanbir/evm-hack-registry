# StakeDAO — [C-01] Missing extra reward per token update on deposit

> **Vulnerability classes:** reward-calculation · reward-theft · reward-accounting

> **Reproduction:** self-contained Foundry PoC, forge-std only.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63598-c-01-missing-update-of-extra-reward-per-token-during-deposit.md -->
<!-- date: 2025-07 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `platform/pashov` · `reward-calculation` · `reward-theft`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — new depositor steals nearly all pending extra rewards |
| **Protocol** | StakeDAO StrategyWrapper |
| **Vulnerable code** | `_deposit` checkpoints `extraRewardPerToken` without `_updateExtraRewardState` |
| **Bug class** | Stale reward index on deposit |
| **Finding** | Pashov · StakeDAO 2025-07-21 · #63598 |

---

## TL;DR

First user deposits and extra rewards are funded. Second user deposits a huge amount without the index updating first, then withdraws/claims — receives ~100k/100001 of rewards that should all go to the first user.

## The vulnerable code

```solidity
// missing: _updateExtraRewardState(rewardTokens);
checkpoint.rewardPerTokenPaid[t] = extraRewardPerToken[t]; // @> VULN stale
```

## Diagrams

```mermaid
sequenceDiagram
    participant First
    participant Wrapper
    participant Vault
    participant Second
    First->>Wrapper: deposit 1e18
    Vault->>Vault: depositRewards 1e20
    Second->>Wrapper: deposit 100000e18
    Note over Wrapper: no updateExtraRewardState
    Second->>Wrapper: withdraw plus claim
    Note over Second: gets nearly all rewards
    First->>Wrapper: claim dust
```

## Impact

Existing depositors lose fair share of extra rewards to flash depositors.

## Fix

**Update the extra reward index before checkpointing a deposit.** `deposit` now calls
`_updateExtraRewardState(rewardTokens)` before it writes `rewardPerTokenPaid`, as `withdraw` and
`claimExtraRewards` already do. That call is the only code change; the other changed lines are
comments. The storage layout and the interface are unchanged. This is the fix StakeDAO shipped
(see Provenance).

```diff
     function deposit(uint256 amount, address receiver) external {
         address[] memory rewardTokens = REWARD_VAULT.getRewardTokens();
-        // FIX: _updateExtraRewardState(rewardTokens);
-        // Missing update — pending vault rewards not folded into extraRewardPerToken
+        _updateExtraRewardState(rewardTokens); // FIX: fold pending vault rewards into extraRewardPerToken first
+        // (uses totalSupply before this deposit, so rewards already in the vault go to existing stakers)
         Checkpoint storage checkpoint = checkpoints[receiver];
-        // Settle existing (using stale index)
+        // Settle existing (using the up-to-date index)
         for (uint256 i; i < rewardTokens.length; i++) {
             address t = rewardTokens[i];
             checkpoint.rewards[t] = _earned(receiver, t);
             // 3. Keep track of the Extra reward tokens checkpoints at deposit time
-            checkpoint.rewardPerTokenPaid[rewardTokens[i]] = extraRewardPerToken[rewardTokens[i]]; // @> VULN: checkpoints against stale extraRewardPerToken (no _updateExtraRewardState) so new depositors share pending extra rewards
+            checkpoint.rewardPerTokenPaid[rewardTokens[i]] = extraRewardPerToken[rewardTokens[i]]; // FIX: checkpoints against the index updated above, so new depositors do not share earlier rewards
         }
```

**Why it stops the exploit.** The attack relies on the second user's checkpoint being taken at
the stale index (0) while 1e20 WETH already sits in the vault. With the fix, the second deposit
first spreads that 1e20 over the 1e18 staked before it, so `extraRewardPerToken` becomes 1e20
(per 1e18 staked) and the second user's `rewardPerTokenPaid` starts there. His withdraw and claim
pay him 0 WETH and the first user claims all 1e20. The run's own check that the second user got
more than the first (`require(secondGot > firstGot, "second stole majority")`) reverts, so the
whole run is rolled back. On the original code the second user takes 99999000009999900000 wei
(100000/100001 of the rewards).

**Provenance.** Pashov's recommendation for C-01 is to call `_updateExtraRewardState(rewardTokens)`
right after `getRewardTokens()` in `_deposit`. The report marks the finding Resolved, with a fixes
review commit in StakeDAO's `contracts-monorepo`, which is not public. StakeDAO's public copy of the
wrapper has that call before the `rewardPerTokenPaid` loop
([StrategyWrapper._updateUserCheckpoint in stake-dao/lending-contracts-audit](https://github.com/stake-dao/lending-contracts-audit/blob/da08e868037036871bc36843b0e291c5959422ca/src/lending/wrappers/StrategyWrapper.sol#L458-L463)).
The patch adds the same call at the same place in this PoC's reduced `deposit()`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63598-c-01-missing-update-of-extra-reward-per-token-during-deposit.sol](patch/src/test/63598-c-01-missing-update-of-extra-reward-per-token-during-deposit.sol);
[test/63598-c-01-missing-update-of-extra-reward-per-token-during-deposit_patch.sol](test/63598-c-01-missing-update-of-extra-reward-per-token-during-deposit_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the second user takes more than 99% of the 1e20 WETH, the first user less than 1% |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `second stole majority`; replaying the same steps, the first user gets 1e20 WETH and the second user 0 |
| `test_patched_rewardsSplitByStakeOverTime` (functionality) | PASS: 100e18 funded before Bob joins all goes to Alice; 40e18 funded after is split 10e18 / 30e18 by stake; both withdraw their stake |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed wrapper. "Go to the fix" stops on the second deposit's
`_updateExtraRewardState` call, which moves the 1e20 into the index before the new checkpoint.

## Sources

- [AuditVault #63598](https://github.com/Auditware/AuditVault/blob/main/findings/63598-c-01-missing-update-of-extra-reward-per-token-during-deposit.md)
- [Pashov StakeDAO 2025-07-21](https://github.com/pashov/audits/blob/master/team/md/StakeDAO-security-review_2025-07-21.md)
