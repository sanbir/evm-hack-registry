# Defi App relock unstakes the gauge and the 100 LP tokens cannot be withdrawn

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/incorrect-order-of-operations

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53445-relocking-through-mfdbaseclaimbounty-leads-to-accounting-err.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 DLP stuck on MFDBase. `withdrawExpiredLocks` reverts and the staker receives 0 |
| **Vulnerable contract** | `MFDBase.stakeLogic` called from `claimBounty` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Relock restores `locked[user]` after the gauge withdraw and never deposits again |

## TL;DR

`claimBounty` always pulls the lock out of the gauge. When auto-relock is on, `stakeLogic` writes `locked[user] = amount` and does not call the gauge deposit hook. The gauge balance is 0, the user accounting still says 100, and the next withdraw underflows. The 100 DLP sits on the staker contract.

## Background

Cantina's February 2025 Defi App review, reported by KlosMitSoss. Staking deposits into a gauge in `_afterStakeHook`. Withdrawals unstake in `_beforeWithdrawExpiredLocks`. `claimBounty` ran that unstake even when the amount was going to be relocked through `stakeLogic`, and `stakeLogic` does not go back through the stake hook.

## The vulnerable code

```solidity
function stakeLogic(uint256 amount, address user) public {
    // @> VULN: relock restores userBalances here and never deposits the unstaked LP back into the gauge
    locked[user] = amount;
}
```

`claimBounty` has already executed `gauge.withdraw(amount)`. The LP tokens are on MFDBase. `stakeLogic` only repairs the user lock.

`MFDBaseFixed.claimBounty` calls `_afterStakeHook` after the relock, which deposits the same amount back into the gauge. `withdrawExpiredLocks` then succeeds and returns the 100 DLP.

## Root cause

The withdraw hook and the relock path are not paired. Unstake is unconditional. Restake updates the balance mapping and skips the gauge. A later withdraw assumes the gauge still holds `locked[user]`.

## Preconditions

- The user has staked 100 DLP, so the gauge balance of the staker equals `locked[user]`.
- Auto-relock is enabled (`autoRelockDisabled` is false). The user calls `setAutoRelock(true)` in this run.
- `claimBounty` is invoked for that user. The bounty manager is the intended caller. The bug is the accounting, not who is allowed to call.

## Attack walkthrough

1. The user approves and stakes 100 DLP. The gauge holds 100 and `locked[user]` is 100.
2. Auto-relock is turned on.
3. `claimBounty` withdraws 100 from the gauge, then `stakeLogic` sets `locked[user]` back to 100.
4. `withdrawExpiredLocks` calls `gauge.withdraw(100)` and reverts on the empty gauge balance.
5. MFDBase still holds 100 DLP. The user holds 0.
6. The fixed path deposits back into the gauge. The same withdraw returns 100 DLP to the user.

## Diagrams

```mermaid
flowchart TD
    A["User stakes 100 DLP into the gauge"] --> B["claimBounty withdraws 100 from the gauge"]
    B --> C["VULN stakeLogic sets locked user back to 100"]
    C --> D["Gauge balance is 0 and the LP sits on MFDBase"]
    D --> E["withdrawExpiredLocks underflows and the user gets 0"]
    B --> F["Control deposits the relock back into the gauge"]
    F --> G["withdrawExpiredLocks returns the 100 DLP"]
```

## Impact

The staker cannot withdraw. 100 DLP is frozen on MFDBase while `locked[user]` still reports 100. The fixed order returns the full 100 to the user and leaves both the gauge and the lock at 0.

## Remediation

Call `_afterStakeHook` after `stakeLogic` when the bounty is relocked, or skip `_beforeWithdrawExpiredLocks` when the funds are not actually leaving. Defi App fixed this in commit 9ad6caf8.

## Fix

**Unstake from the gauge only when claimBounty is not relocking.** `claimBounty` now reads
`autoRelockDisabled` first and calls `_beforeWithdrawExpiredLocks` only when the lock is not
being relocked. Storage layout and the external interface are unchanged. This is the fix on
Defi App's live Base staker
([MFDBase implementation](https://basescan.org/address/0xb50411b9cd813db5f992fe910d69f8afc1573101#code)):
`claimBounty` computes `isRelock` and runs `_beforeWithdrawExpiredLocks` only when `!isRelock`.

```diff
     function claimBounty(address _user, bool) external returns (uint256 amount) {
         amount = locked[_user];
-        _beforeWithdrawExpiredLocks(amount);
         bool _isRelock = !autoRelockDisabled[_user];
+        // Withdraw from the gauge only when the lock is not being relocked
+        if (!_isRelock) {
+            _beforeWithdrawExpiredLocks(amount);
+        }
         if (_isRelock) {
             stakeLogic(amount, _user);
         }
```

**Why it stops the exploit.** The harm is the unpaired unstake: `claimBounty` pulled 100 DLP
out of the gauge, `stakeLogic` wrote `locked[user] = 100` without depositing again, and
`withdrawExpiredLocks` underflowed on the empty gauge. With the fix the relock path never
withdraws, so the gauge still holds 100. The same `withdrawExpiredLocks` then succeeds and
pays the user. The PoC's check that the user is still locked (`require(..., "user still locked")`)
reverts, `run()` is rolled back, the user still holds the 100 DLP mint, and MFDBase holds 0.

**Provenance.** Cantina's recommendation is to call `_beforeWithdrawExpiredLocks` inside
`claimBounty` only if the funds are not going to be relocked
([report](https://cdn.cantina.xyz/reports/cantina_competition_defi_app_february2025.pdf)).
The report records the team as fixing this in commit `9ad6caf8`; that commit is not in a
public repository. The verified live implementation matches the recommendation. The
Remediation section also lists restaking through `_afterStakeHook`; that is the PoC's
`MFDBaseFixed` control, not the shipped `claimBounty` change. The patch applies only the
shipped branch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/53445-relocking-through-mfdbaseclaimbounty-leads-to-accounting-err.sol](patch/src/test/53445-relocking-through-mfdbaseclaimbounty-leads-to-accounting-err.sol);
[test/53445-relocking-through-mfdbaseclaimbounty-leads-to-accounting-err_patch.sol](test/53445-relocking-through-mfdbaseclaimbounty-leads-to-accounting-err_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_relock_locks_lp_tokens` (control, original code) | PASS: withdraw reverts, gauge empty, 100 DLP stuck on the staker, user holds 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `user still locked`; user holds 100 DLP, staker holds 0 |
| `test_patched_relockKeepsGaugeAndWithdrawWorks` (functionality) | PASS: relock leaves 100 in the gauge and withdraw returns 100 DLP; with auto-relock off, `claimBounty` still unstakes |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed staker. "Go to the fix" stops on the `if (!_isRelock)` check that
skips the gauge withdraw.

## How to reproduce

```bash
cd 53445-relocking-through-mfdbaseclaimbounty-leads-to-accounting-err_exp
forge test -vv
```

`test_exploit_relock_locks_lp_tokens` asserts the withdraw reverts, the gauge is empty, and 100 DLP remains on the staker. `test_control_restake_lets_user_withdraw` asserts the user receives 100 DLP back. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53445-relocking-through-mfdbaseclaimbounty-leads-to-accounting-err.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_competition_defi_app_february2025.pdf
