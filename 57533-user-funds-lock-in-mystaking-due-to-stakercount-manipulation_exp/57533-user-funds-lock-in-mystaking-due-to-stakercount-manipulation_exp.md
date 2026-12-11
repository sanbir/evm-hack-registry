# Magic Yearn MyStaking: a non-staker can zero stakerCount

> **Vulnerability classes:** vuln/dos/frozen-funds
>
> **Reproduction:** faithful local reproduction of AuditVault 57533. `withdraw` decrements `stakerCount` without checking that the caller has a share.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57533-user-funds-lock-in-mystaking-due-to-stakercount-manipulation.md -->
<!-- date: 2022-08 -->

## Root cause

`stake` increments `stakerCount` only when a user goes from zero shares to a position. `withdraw` always executes `stakerCount -= 1`. A caller with zero shares can drive the counter to zero. The real staker's later withdraw underflows and reverts.

```solidity
uint256 share = shares[msg.sender];
shares[msg.sender] = 0;
// @> VULN: stakerCount decreases even when the caller has no share
stakerCount -= 1;
if (share > 0) token.transfer(msg.sender, share);
```

## Attack path

```mermaid
flowchart TD
    A["Victim stakes 1000 STK"] --> B["stakerCount is 1"]
    B --> C["Attacker with zero shares calls withdraw"]
    C --> D["stakerCount becomes 0"]
    D --> E["Victim withdraw underflows and reverts"]
    E --> F["1000 STK stays in MyStaking"]
```

## Impact

The victim's 1,000 STK cannot be withdrawn. The attacker's call moved no tokens. The fixed `withdraw` requires `share > 0`, so the zero-share call reverts and the victim exits with their 1,000 STK.

## Fix

**Reject withdraw from a caller with no share.** `withdraw()` now requires `share > 0` before it
clears the share and decrements `stakerCount`. The require takes the place of the VULN comment, so
the line numbers stay the same. The storage layout and the interface are unchanged.

```diff
     function withdraw() external {
         uint256 share = shares[msg.sender];
+        require(share > 0, "not staker"); // FIX: only a real staker may decrement stakerCount
         shares[msg.sender] = 0;
-        // @> VULN: stakerCount decreases even when the caller has no share
         stakerCount -= 1;
         if (share > 0) token.transfer(msg.sender, share);
     }
```

**Why it stops the exploit.** The attack is the exploit contract's own `withdraw()` with a share
of 0. On the patched code that call reverts with `not staker` before `stakerCount -= 1` runs, so
the counter stays at 1 for the victim's stake. `run()` reverts as a whole and no STK is locked.
When the test replays the steps one by one against the patched contracts, the zero-share withdraw
reverts, `stakerCount` stays at 1, and the victim withdraws all 1,000 STK.

**Provenance.** Zokyo's recommendation in the
[Magic Yearn report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-08-17-Magic%20Yearn.md):
check that the user's share is greater than 0 before withdraw. The re-audit comment says
"Resolved", but the report links no fix commit and the Magic Yearn source is not public, so the
patch implements the recommendation as written. The `if (share > 0)` guard on the transfer is now
redundant. It is left in place to keep the change minimal.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57533-user-funds-lock-in-mystaking-due-to-stakercount-manipulation.sol](patch/src/test/57533-user-funds-lock-in-mystaking-due-to-stakercount-manipulation.sol);
[test/57533-user-funds-lock-in-mystaking-due-to-stakercount-manipulation_patch.sol](test/57533-user-funds-lock-in-mystaking-due-to-stakercount-manipulation_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_zero_share_withdraw_locks_staker` (control, original code) | PASS: `stakerCount` zeroed, victim's withdraw fails, 1,000 STK stuck |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not staker`, 0 STK locked; step by step: the zero-share withdraw reverts, `stakerCount` stays 1, the victim withdraws 1,000 STK |
| `test_patched_stakeAndWithdrawStillWork` (functionality) | PASS: two stakers (a top-up does not count twice) each withdraw their full share, a repeat withdraw is rejected, a re-stake is counted again |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `require(share > 0)` that rejects
the attacker's withdraw.

## PoC

```bash
cd 57533-user-funds-lock-in-mystaking-due-to-stakercount-manipulation_exp
forge test -vv
```

## Sources

- AuditVault finding 57533
- Zokyo, Magic Yearn, 2022-08-17: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-08-17-Magic%20Yearn.md
