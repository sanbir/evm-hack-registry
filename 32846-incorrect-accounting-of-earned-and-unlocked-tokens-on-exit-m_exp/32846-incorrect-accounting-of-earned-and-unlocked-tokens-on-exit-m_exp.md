# Radiant — exit leaves earned and unlocked set and freezes 50 RDNT

> **Vulnerability classes:** vuln/logic/state-update · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/32846-incorrect-accounting-of-earned-and-unlocked-tokens-on-exit-m.md -->
<!-- date: 2023-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Radiant MultiFeeDistribution |
| **Finding** | OpenZeppelin Radiant audit, AuditVault 32846 |
| **Vulnerable code** | `MultiFeeDistribution.exit` |
| **Harm** | Exit pays 100 RDNT. The remaining 50 RDNT lock reverts and stays in the contract |
| **Chain** | local synthetic |

## TL;DR

`exit` deletes `userEarnings` and subtracts the paid amount from `total`. It does not set `unlocked` or `earned` to 0. A staker with 40 unlocked, 60 earned, and 50 locked receives 100 RDNT. `total` is 50, but `unlocked` is still 40 and `earned` is still 60. `withdrawLock` subtracts that stale withdrawable balance from `total` and underflows. The 50 RDNT stays in the contract. The fixed exit zeroes both fields, and the same lock then withdraws.

## The vulnerable code

```solidity
delete userEarnings[onBehalfOf];
Balances storage bal = balances[onBehalfOf];
// @> VULN: total is reduced but unlocked and earned are left unchanged
bal.total = bal.total - amount - penaltyAmount;
_withdrawTokens(onBehalfOf, amount, penaltyAmount, burnAmount, claimRewards);
```

`withdrawableBalance` still reads `balances[user].earned` and `balances[user].unlocked`. After the array delete, the earned amount looks entirely unvested, so a later call also recomputes a penalty on tokens that were already paid.

## Root cause

Exit updates one view of the position, `userEarnings` and `total`, and leaves the two fields `withdrawableBalance` actually sums. The next function that subtracts a withdrawable amount from `total` underflows.

## Preconditions

The staker's position is 40 RDNT unlocked, 60 RDNT earned and already vested, and 50 RDNT locked. The contract holds 150 RDNT.

## Attack walkthrough

1. `exit` computes a 100 RDNT withdrawable balance and a 0 penalty.
2. It deletes the earnings array and sets `total` to 50.
3. It transfers 100 RDNT.
4. `unlocked` is still 40 and `earned` is still 60.
5. `withdrawLock` reverts. The contract balance is 50 RDNT.

The control sets `unlocked` and `earned` to 0 before the transfer. `withdrawLock` then pays the 50 RDNT and the contract balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Position is 40 unlocked, 60 earned, 50 locked"] --> B["exit deletes earnings and pays 100 RDNT"]
    B --> C["total is 50 but unlocked and earned stay set"]
    C --> D["withdrawLock subtracts the stale balance"]
    D --> E["The subtraction underflows"]
    E --> F["50 RDNT remains in the contract"]
```

## Impact

The staker who calls the normal exit cannot retrieve the 50 RDNT still locked. Later `withdraw` and `exit` calls for that account revert on the `total` update. The fixed path returns all 150 RDNT.

## Remediation

In `exit`, set `unlocked` and `earned` to 0 and reduce `total` by those two fields before the token transfer, which is what the later Radiant commit does.

## Fix

**Reset unlocked and earned in exit and take them out of total.** `exit` now subtracts
`bal.unlocked + bal.earned` from `total` and sets both fields to 0. Nothing else changes: the
storage layout, the interface, `withdrawableBalance`, `withdrawLock` and the PoC's `exitFixed`
are as before. This is the fix Radiant shipped: OpenZeppelin marks the finding resolved in
v2-core PR #66 (commit `1830760`), and the verified Radiant `MultiFeeDistribution`
implementation on Arbitrum (`0xf8c0cf497bf140aa362e65e3252dd9cb6e61e0e7`, behind the proxy
`0x76ba3eC5f5adBf1C58c91e86502232317EEA72dE`) has this `exit`.

```diff
         delete userEarnings[onBehalfOf];
         Balances storage bal = balances[onBehalfOf];
-        // @> VULN: total is reduced but unlocked and earned are left unchanged
-        bal.total = bal.total - amount - penaltyAmount;
+        bal.total = bal.total - (bal.unlocked + bal.earned); // FIX: exit empties unlocked and earned
+        bal.unlocked = 0; // FIX: reset, as the fixed Radiant exit does
+        bal.earned = 0; // FIX: reset, so withdrawableBalance reads 0
         _withdrawTokens(onBehalfOf, amount, penaltyAmount, burnAmount, claimRewards);
     }
```

**Why it stops the exploit.** The freeze comes from `withdrawLock` subtracting the stale
withdrawable amount (40 unlocked + 60 earned) from a `total` that `exit` already reduced to 50.
With the fix, `exit` still pays 100 RDNT and `total` is still 50, but `unlocked` and `earned` are
0, so `withdrawableBalance` returns 0 and `withdrawLock` computes 50 - 50 = 0 and transfers the
50 RDNT lock. The PoC's run requires the lock call to have reverted; it does not, so the run
reverts with `lock moved` and is rolled back. Making the same two calls directly, the staker
ends with all 150 RDNT and the contract holds 0.

**Provenance.** Radiant's shipped fix, from the deployed source above (the v2-core repository the
audit links is no longer public). Radiant writes the subtraction as
`bal.total - bal.unlocked - bal.earned`; the patch writes it as one subtraction of the sum, with
the same result. With Radiant's exact text, `exit` would be identical to the PoC's `exitFixed`
and the via-IR optimizer merges identical functions, so the Playground would attribute `exit`'s
steps to `exitFixed`'s lines.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/32846-incorrect-accounting-of-earned-and-unlocked-tokens-on-exit-m.sol](patch/src/test/32846-incorrect-accounting-of-earned-and-unlocked-tokens-on-exit-m.sol);
[test/32846-incorrect-accounting-of-earned-and-unlocked-tokens-on-exit-m_patch.sol](test/32846-incorrect-accounting-of-earned-and-unlocked-tokens-on-exit-m_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attack` (control, original code) | PASS: exit pays 100 RDNT, `withdrawLock` reverts, 50 RDNT frozen, `unlocked` 40 and `earned` 60 left set |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `lock moved`; called directly, exit pays 100 RDNT, `unlocked` and `earned` are 0, `withdrawLock` pays the 50 RDNT lock, staker holds 150 RDNT, contract 0 |
| `test_patched_exitWithVestingPenalty` (functionality) | PASS: with the 60 earned still vesting, exit pays the 40 unlocked and charges the 60 as penalty + burn, both fields are reset, `withdrawableBalance` then reads 0, and the 50 RDNT lock still withdraws |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the line in `exit` that takes
`unlocked` and `earned` out of `total`.

## How to reproduce

```bash
cd 32846-incorrect-accounting-of-earned-and-unlocked-tokens-on-exit-m_exp
forge test -vv
```

## Sources

- AuditVault finding 32846
- https://blog.openzeppelin.com/radiant
- radiant-capital/v2-core `MultiFeeDistribution.sol` at `e8f21f103e17736907b62809d1ad902febc53714`, fixed in commit `1830760`
