# BaseGauge — the boost basis points replace the reward share

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/arithmetic/precision-loss`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66157-c-03-incorrect-boost-application-leads-to-inflated-rewards-i.md -->
<!-- date: 2025-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Regnum Aurum BaseGauge |
| **Finding** | Pashov Audit Group C-03, AuditVault 66157 |
| **Vulnerable code** | `_calculatePendingRewards` assigns `boost` to `userShare` |
| **Harm** | Alice is paid 20000 wei. The control pays 200 ether. |
| **Chain** | local synthetic |

## TL;DR

Alice's base reward share is 100 ether and her boost is 20000, which means 2x in basis points. `_calculatePendingRewards` replaces the share with that 20000 instead of computing `userShare * boost / WEIGHT_PRECISION`. She claims 20000 wei. The gauge keeps the rest of the 200 ether it was funded with. The control multiplies and pays 200 ether.

## The vulnerable code

```solidity
uint256 boost = _applyBoost(user, userShare);
userShare = boost > 0 ? boost : userShare;
```

`_updateUserReward` in the report scales with `WEIGHT_PRECISION`. The fix is `userShare * boost / WEIGHT_PRECISION`.

## Root cause

`_applyBoost` returns a basis-point multiplier. The pending-reward function treats that return value as the token amount.

## Preconditions

Alice's stake is the whole gauge, 1000 ether. Accrued rewards make her base share 100 ether. The boost function returns 20000. The gauge holds 200 ether of reward tokens, which is the 2x amount.

## Attack walkthrough

1. The preview computes `1000 ether * 100 ether / 1000 ether`, which is 100 ether.
2. `_applyBoost` returns 20000.
3. The assignment stores 20000 as `userShare`.
4. `getReward` transfers 20000 wei to Alice.
5. The control computes `100 ether * 20000 / 10000` and pays the staker 200 ether.

## Diagrams

```mermaid
flowchart TD
    A["Base share is 100 ether"] --> B["Boost returns 20000"]
    B --> C["VULN: share is replaced by 20000"]
    C --> D["Alice is paid 20000 wei"]
    D --> E["Scaled boost pays 200 ether"]
```

## Impact

Alice receives 20000 wei instead of 200 ether. The unpaid rewards stay in the gauge. A gauge that divides by `WEIGHT_PRECISION` pays the staker 200 ether.

## Remediation

Set `userShare` to `userShare * boost / WEIGHT_PRECISION` when the boost is non-zero.

## Fix

**Scale the reward share by the boost instead of replacing it.** In `_calculatePendingRewards`,
a non-zero boost now multiplies the base share and divides by `WEIGHT_PRECISION`, the formula
`_updateUserReward` already uses. That one line (and its comment) is the only change: the storage
layout, the interface and `_applyBoost` are as before.

```diff
         userShare = stake[user] * accrued / totalStake;
         uint256 boost = _applyBoost(user, userShare);
         if (!scaleBoost) {
-            // @> VULN: the basis-point boost replaces the token share
-            userShare = boost > 0 ? boost : userShare;
+            // FIX: scale the token share by the basis-point boost
+            userShare = boost > 0 ? (userShare * boost) / WEIGHT_PRECISION : userShare;
         } else {
             userShare = boost > 0 ? (userShare * boost) / WEIGHT_PRECISION : userShare;
         }
```

**Why it stops the exploit.** The harm is the share being overwritten by the boost: Alice's
100 ether base share became 20000 wei. With the fix the same inputs give
100 ether * 20000 / 10000 = 200 ether. The run's check that the preview is the 20000 basis points
(`require(preview == 20_000, ...)`) reverts with `preview was not the boost bps`, so no 20000 wei
payout happens and the gauge keeps its 200 ether. Calling `getReward` for Alice afterwards pays
her the full 200 ether and empties the gauge.

**Provenance.** Pashov Audit Group's recommendation for C-03: replace
`boost > 0 ? boost : userShare` with `boost > 0 ? (userShare * boost) / WEIGHT_PRECISION : userShare`.
No shipped fix could be checked: the report linked under Sources is no longer in
`pashov/audits`, and the Regnum Aurum contracts repository is private. The patch applies the
recommended line in place.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66157-c-03-incorrect-boost-application-leads-to-inflated-rewards-i.sol](patch/src/test/66157-c-03-incorrect-boost-application-leads-to-inflated-rewards-i.sol);
[test/66157-c-03-incorrect-boost-application-leads-to-inflated-rewards-i_patch.sol](test/66157-c-03-incorrect-boost-application-leads-to-inflated-rewards-i_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: Alice is paid 20000 wei; the scaling control pays 200 ether |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `preview was not the boost bps`; pending reward 200 ether, `getReward` pays Alice 200 ether |
| `test_patched_boostScalesTheShare` (functionality) | PASS: a 30 ether share pays 60 ether, the same as the scaling gauge; a 1 wei share becomes 2 wei |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed gauge. "Go to the fix" stops on the line that now multiplies the share
by the boost.

## How to reproduce

```bash
cd 66157-c-03-incorrect-boost-application-leads-to-inflated-rewards-i_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66157-c-03-incorrect-boost-application-leads-to-inflated-rewards-i.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
