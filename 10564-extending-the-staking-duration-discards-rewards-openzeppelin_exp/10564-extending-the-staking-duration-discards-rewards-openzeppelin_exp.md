# Origin `extend` discards 50 OGV of rewards

> **Vulnerability classes:** vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/10564-extending-the-staking-duration-discards-rewards-openzeppelin.md -->
<!-- date: 2022-07 -->

## Key info

| | |
|---|---|
| **Protocol** | Origin OGV staking |
| **Finding** | OpenZeppelin, AuditVault 10564 |
| **Vulnerable code** | `OgvStaking.extend` |
| **Harm** | Bob loses 50 OGV; the 50 stays in the staking contract |
| **Chain** | local synthetic |

## TL;DR

Alice and Bob each stake 100 points. 100 OGV of rewards accrue. Alice's `collectRewards` updates `accRewardPerShare` and pays her 50, which leaves Bob owed 50. `extend` writes `rewardDebt = balance * acc / 1e12` and does not call `_collectRewards`, so Bob's claim becomes 0. A later collect pays him nothing. The 50 remains in the staking contract. Collecting before `extend` pays the 50.

## The vulnerable code

```solidity
_mint(msg.sender, newPoints - oldPoints);
// @> VULN: rewardDebt is updated here with no prior _collectRewards, so the outstanding rewards are discarded
rewardDebt[msg.sender] = (balanceOf(msg.sender) * accRewardPerShare) / 1e12;
```

## Root cause

`rewardDebt` is an absolute debt. It is only meaningful if `_collectRewards` has just paid `balance * acc / 1e12 - rewardDebt`. `extend` updates the debt as if that payment happened. It did not, so the outstanding rewards are zeroed.

## Preconditions

Another staker has already collected, so `accRewardPerShare` reflects rewards Bob has not been paid. Bob then calls `extend`. Both stakes are 100 points and the reward pot is 100 OGV.

## Attack walkthrough

1. 100 OGV is funded and Alice collects. She receives 50. `accRewardPerShare` becomes `5e11`.
2. `previewRewards(Bob)` is 50 OGV.
3. Bob calls `extend(0, 14 days)`.
4. `rewardDebt` snaps to 50 OGV. Preview drops to 0.
5. Bob's collect transfers 0. The staking contract's OGV balance is 50 higher than before the rewards arrived, and that 50 is unclaimable by Bob.

## Diagrams

```mermaid
flowchart TD
    A["Alice and Bob each stake 100"] --> B["100 OGV of rewards is funded"]
    B --> C["Alice collects and is paid 50"]
    C --> D["Bob is owed 50"]
    D --> E["VULN: extend snaps rewardDebt"]
    E --> F["Bob collects 0 and 50 OGV is stranded"]
```

## Impact

Bob loses 50 OGV of rewards he had already earned. The tokens sit in the staking contract. The control calls `collectRewards` before `extend` and Bob's balance is 50 OGV.

## Remediation

Call `_collectRewards` before updating `rewardDebt` in `extend`, or store debt per share so a balance change cannot erase unpaid rewards.

## Fix

**Collect the caller's rewards at the start of extend().** `extend()` now calls
`_collectRewards(msg.sender)` before it reads or changes the lockup, so the rewards Bob is owed
are paid before `rewardDebt` is rewritten. The `rewardDebt` write at the end of `extend()` stays;
only its comment changes. Storage layout and interface are unchanged. This is the change Origin
shipped in [ousd-governance PR #88](https://github.com/OriginProtocol/ousd-governance/pull/88).

```diff
     function extend(uint256 lockupId, uint256 duration) external {
+        _collectRewards(msg.sender); // FIX: pay the outstanding rewards before rewardDebt is rewritten
         Lockup memory lockup = lockups[msg.sender][lockupId];
         uint256 oldAmount = lockup.amount;
         uint256 oldEnd = lockup.end;
@@
         lockup.points = newPoints;
         lockups[msg.sender][lockupId] = lockup;
         _mint(msg.sender, newPoints - oldPoints);
-        // @> VULN: rewardDebt is updated here with no prior _collectRewards, so the outstanding rewards are discarded
+        // rewardDebt is rewritten only after _collectRewards (top of extend) has paid what was owed
         rewardDebt[msg.sender] = (balanceOf(msg.sender) * accRewardPerShare) / 1e12;
     }
```

**Why it stops the exploit.** After Alice's collect, `accRewardPerShare` is `5e11` and Bob's
`rewardDebt` is 0, so he is owed `100e18 * 5e11 / 1e12 - 0 = 50e18`. The patched `extend()`
transfers those 50 OGV to him first; the later `rewardDebt = 50e18` then records rewards he has
actually received. Bob ends with 50 OGV, the later collect correctly pays 0, and the staking
contract holds only the 200 OGV of stakes. The PoC's `run()` requires Bob to have been paid
nothing, so on the patched code it reverts with `bob was paid nothing`.

**Provenance.** OpenZeppelin's H-01 said a `_collectRewards` call in `extend` would mitigate the
issue and recommended migrating to a per-share debt (`rewardDebtPerShare`) to remove the two-step
bookkeeping. Origin's PR #88 ("OZ H-01 Add missing collectRewards() to extend()", merge commit
`1ad2a64`) did both, and PR #98 later adjusted `_collectRewards` for a zero total supply. The
patch takes only the part of PR #88 that fixes this bug, the added `_collectRewards` call. With
it, the absolute `rewardDebt` write that follows is correct, so the debt-per-share migration is
not needed to stop this loss.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/10564-extending-the-staking-duration-discards-rewards-openzeppelin.sol](patch/src/test/10564-extending-the-staking-duration-discards-rewards-openzeppelin.sol);
[test/10564-extending-the-staking-duration-discards-rewards-openzeppelin_patch.sol](test/10564-extending-the-staking-duration-discards-rewards-openzeppelin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_extend_discards_50` (control, original code) | PASS: Bob receives 0 OGV; 50 OGV stays in the staking contract |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `bob was paid nothing`; staking keeps its 200 OGV of stakes, Bob's 100 points intact |
| `test_patched_extendPaysOwedRewards` (same steps without the PoC's requires) | PASS: `extend()` pays Bob 50 OGV, preview drops to 0, the later collect pays nothing more, staking holds only the 200 OGV of stakes |
| `test_patched_extendThenNextRewardsSplitFairly` (functionality) | PASS: lock end moves to +14 days; a second 100 OGV round still pays 50 each, totals 100 / 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed staking contract. "Go to the fix" stops on the `_collectRewards`
call at the top of `extend()`, which pays Bob his 50 OGV.

## How to reproduce

```bash
cd 10564-extending-the-staking-duration-discards-rewards-openzeppelin_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/10564-extending-the-staking-duration-discards-rewards-openzeppelin.md
- OpenZeppelin: https://blog.openzeppelin.com/origin-governance-audit/
- Audited function: https://github.com/OriginProtocol/ousd-governance/blob/2b9761606d4ac4062b69367ebbad88220cea45ce/contracts/OgvStaking.sol#L127
