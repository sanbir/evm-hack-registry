# Kinetiq — Some stakers may fail to withdraw staking HYPE

> **Vulnerability classes:** vuln/reward-accounting · dos/lockup · loss-of-funds/locked-funds

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58614-h-06-some-stakers-may-fail-to-withdraw-staking-hype-pashov-a_exp.sol](test/58614-h-06-some-stakers-may-fail-to-withdraw-staking-hype-pashov-a_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58614-h-06-some-stakers-may-fail-to-withdraw-staking-hype-pashov-a.md -->
<!-- date: 2025-02 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `sector/liquid-staking` · `reward-accounting` · `dos-resistance` · `dos/lockup` · `loss-of-funds/locked-funds` · `known-pattern`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — withdrawals ignore `hypeBuffer` and force validator undelegation; can revert when current validator has insufficient stake |
| **Protocol** | Kinetiq — StakingManager buffer |
| **Vulnerable code** | `queueWithdrawal` → always `_withdrawFromValidator` |
| **Bug class** | Buffer not used on exit (Lido-style buffer inverted) |
| **Finding** | Pashov Audit Group · Kinetiq 2025-02-26 · #58614 · H-06 |
| **Report** | [Kinetiq-security-review_2025-02-26](https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58614-h-06-some-stakers-may-fail-to-withdraw-staking-hype-pashov-a.md) |
| **Status** | Audit finding. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Stake path fills `hypeBuffer` up to `targetBuffer` before delegating.
2. `queueWithdrawal` **never** spends the buffer; it always undelegates from `currentDelegation`.
3. After a delegation switch to a validator with 0 stake, even a buffer-covered withdrawal reverts.
4. Control path that drains buffer first succeeds for the same request.
5. Fix: service from buffer first; only undelegate the shortfall.

---

## The vulnerable code

```solidity
_withdrawFromValidator(currentDelegation, amount); // @> VULN
// FIX: use hypeBuffer first, then undelegate remainder
```

---

## Root cause

The buffer exists only on the deposit path. Exit logic treats every withdrawal as a validator exit, defeating the reserve and coupling user exits to the **current** validator's L1 balance (which may be empty after rebalance).

## Preconditions

- Non-zero `targetBuffer` with buffer actually filled.
- `currentDelegation` has less stake than the withdrawal (e.g. after `setDelegation` to a fresh validator).

## Attack walkthrough

1. Stake 100 HYPE with `targetBuffer = 50` → 50 buffer, 50 on VAL_A.
2. Operator sets current delegation to VAL_B (0 stake).
3. User queues 40 HYPE — buffer has 50, but code undelegates 40 from VAL_B → **revert**.
4. Fixed path consumes 40 from buffer and succeeds.

## Diagrams

```mermaid
sequenceDiagram
    participant User
    participant SM as StakingManager
    participant Buf as hypeBuffer
    participant ValB as VAL_B
    User->>SM: stake 100 HYPE
    SM->>Buf: fill 50
    Note over SM: switch delegation to VAL_B
    User->>SM: queueWithdrawal 40
    SM->>ValB: undelegate 40
    ValB-->>SM: revert insufficient stake
    Note over Buf: 50 unused
```

## Impact

Stakers can be unable to queue withdrawals despite idle buffer liquidity. Combined with rebalancing (L-08-adjacent), this becomes a selective / systemic exit DoS and forces unnecessary validator exits when the buffer could have paid.

## Fix

**Pay withdrawals from hypeBuffer first and undelegate only the shortfall.** `queueWithdrawal()`
takes `min(amount, hypeBuffer)` out of the buffer and calls `_withdrawFromValidator` only for the
remainder, if there is one. Three lines change in place; the storage layout, the interface and
the stake path are as before.

```diff
         address current = currentDelegation;
         require(current != address(0), "No delegation set");
 
-        // Source: queueWithdrawal always undelegate full amount from current validator.
-        _withdrawFromValidator(current, amount); // @> VULN: never services withdrawal from hypeBuffer first — forces validator exit even when buffer covers the amount
-        // FIX: pull from hypeBuffer first; only undelegate the shortfall.
+        uint256 fromBuffer = amount < hypeBuffer ? amount : hypeBuffer; // FIX: service the withdrawal from hypeBuffer first
+        hypeBuffer -= fromBuffer;
+        if (amount > fromBuffer) _withdrawFromValidator(current, amount - fromBuffer); // FIX: undelegate only the shortfall
     }
```

**Why it stops the exploit.** The staker gets stuck because a 40 HYPE withdrawal is sent in full
to the current validator, VAL_B, which holds no stake, while 50 HYPE sits in the buffer. With the
fix the 40 HYPE comes out of the buffer (50 → 10), nothing is left to undelegate, and the
withdrawal is queued without touching VAL_B. The run's check that the withdrawal failed
(`require(withdrawFailed, ...)`) then reverts with `queue should fail without buffer use`.
Replaying the same steps on the patched manager: 40 HYPE pending, buffer 10 HYPE, no validator
exit, VAL_A still holds its 50 HYPE.

**Provenance.** Pashov recommended servicing withdrawals from the buffer before validator exits.
The audited repository (kinetiq-research/lst) is private, but Kinetiq's later `StakingManager`,
published for the [Code4rena Kinetiq audit](https://github.com/code-423n4/2025-04-kinetiq/blob/main/src/StakingManager.sol),
does this in `_withdrawFromValidator`: for a user withdrawal it takes
`Math.min(amount, hypeBuffer)` from the buffer, returns if that covers it, and queues only the
rest on the validator. The patch puts the same logic at the call site in `queueWithdrawal`,
because in this reduction `_withdrawFromValidator` is also used by the PoC's control path
`queueWithdrawalFixed`, which already debits the buffer itself.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58614-h-06-some-stakers-may-fail-to-withdraw-staking-hype-pashov-a.sol](patch/src/test/58614-h-06-some-stakers-may-fail-to-withdraw-staking-hype-pashov-a.sol);
[test/58614-h-06-some-stakers-may-fail-to-withdraw-staking-hype-pashov-a_patch.sol](test/58614-h-06-some-stakers-may-fail-to-withdraw-staking-hype-pashov-a_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_bufferIgnored_withdrawFails` (control, original code) | PASS: the 40 HYPE withdrawal reverts with 50 HYPE in the buffer |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `queue should fail without buffer use`; replayed step by step, 40 HYPE is queued from the buffer (50 → 10), no validator exit, VAL_A keeps 50 HYPE |
| `test_patched_shortfallUndelegatedFromValidator` (functionality) | PASS: 70 HYPE with 50 in the buffer undelegates only 20 from VAL_A; with an empty buffer 30 comes fully from VAL_A; a refilled 10 HYPE buffer covers the next 10 HYPE with no validator exit |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops on the line that takes the withdrawal
out of the buffer.

## Sources

- [AuditVault finding #58614](https://github.com/Auditware/AuditVault/blob/main/findings/58614-h-06-some-stakers-may-fail-to-withdraw-staking-hype-pashov-a.md)
- [Pashov Kinetiq review 2025-02-26](https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md)
- Reduced source: [kinetiq-research/lst @ c83aa17](https://github.com/kinetiq-research/lst/tree/c83aa178eb429a7e084bdda402aadafe1a58dcc6) — `StakingManager.queueWithdrawal`
