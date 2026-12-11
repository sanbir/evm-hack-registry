# BOB Staking — instantWithdraw does not transfer amountForContract

> **Vulnerability classes:** vuln/logic/frozen-funds · reward-accounting · temporary

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63717-c-01-instantwithdraw-does-not-transfer-amountforcontract-lo_exp.sol](test/63717-c-01-instantwithdraw-does-not-transfer-amountforcontract-lo_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63717-c-01-instantwithdraw-does-not-transfer-amountforcontract-lo.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `sector/governance` · `platform/pashov` · `frozen-funds` · `reward-accounting` · `reentrancy-guard` · `vote-delegation-loop`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — early-withdraw penalty permanently stuck in surrogate; paper rewards inflated |
| **Protocol** | BOB Staking |
| **Vulnerable code** | `BobStaking.instantWithdraw` — missing transfer of `_amountForContract` from surrogate |
| **Bug class** | Incomplete token path when stake is delegated |
| **Finding** | Pashov BOB-Staking security review 2025-10-18 · #63717 |
| **Report** | [Pashov BOB-Staking review](https://github.com/pashov/audits/blob/master/team/md/BOB-Staking-security-review_2025-10-18.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63717-c-01-instantwithdraw-does-not-transfer-amountforcontract-lo.md) |
| **Status** | Audit finding — resolved per report. Reproduced as a reduced local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Delegated stake lives in a `DelegationSurrogate`.
2. `instantWithdraw` pulls only `_amountForUser` from the surrogate.
3. `_amountForContract` (penalty) is never transferred back to BobStaking.
4. Penalty tokens freeze in the surrogate while `rewardTokenBalance` is increased on paper.

---

## The vulnerable code

```solidity
if (stakers[_stakeMsgSender()].governanceDelegatee != address(0)) {
    DelegationSurrogate surrogate = storedSurrogates[...];
    IERC20(stakingToken).safeTransferFrom(address(surrogate), _receiver, _amountForUser);
    // @> VULN: missing safeTransferFrom(surrogate, address(this), _amountForContract)
} else {
    IERC20(stakingToken).safeTransfer(_receiver, _amountForUser);
}
```

---

## Root cause

The delegated and non-delegated withdraw paths are asymmetric: only the non-delegated path leaves the penalty in the staking contract naturally. The delegated path never repatriates it.

## Preconditions

- Staker has non-zero stake and a non-zero governance delegatee (tokens in surrogate).
- Instant withdraw allowed (not locked / no unbond started).
- `instantWithdrawalRate &lt; 100` so a non-zero penalty exists.

## Attack walkthrough

1. Stake 1 BOB; whitelist and set a governance delegatee (tokens → surrogate).
2. Call `instantWithdraw` (50% rate).
3. User receives 0.5 BOB; 0.5 BOB remains in the surrogate forever.
4. Staking contract balance unchanged; `rewardTokenBalance` claims +0.5 on paper.

## Diagrams

```mermaid
flowchart TD
    A["Stake then delegate"] --> B["Tokens in surrogate"]
    B --> C["instantWithdraw"]
    C --> D["Pull amountForUser only"]
    D --> E["VULN: amountForContract never moved"]
    E --> F["Penalty stuck in surrogate"]
    F --> G["Paper rewardTokenBalance inflated"]
```

---

## Impact

Penalty value that should fund rewards is permanently unrecoverable. Accounting overstates reward inventory, risking insolvency for later claimers.

## Fix

**Pull the penalty out of the surrogate into BobStaking on a delegated instant withdraw.** In the
delegated branch of `instantWithdraw`, a second `transferFrom` moves `_amountForContract` (the
early-withdraw penalty) from the `DelegationSurrogate` to BobStaking, after the user's share is
paid. That is the only change: the non-delegated branch, the storage layout and the interface are
as before.

```diff
         if (st.governanceDelegatee != address(0)) {
             // Tokens live in the surrogate
             DelegationSurrogate surrogate = storedSurrogates[st.governanceDelegatee];
-            // FIX: also safeTransferFrom(surrogate, address(this), _amountForContract);
-            stakingToken.transferFrom(address(surrogate), _receiver, _amountForUser); // @> VULN: only amountForUser pulled; amountForContract stays in surrogate
+            stakingToken.transferFrom(address(surrogate), _receiver, _amountForUser);
+            stakingToken.transferFrom(address(surrogate), address(this), _amountForContract); // FIX: the penalty leaves the surrogate too
         } else {
             stakingToken.transfer(_receiver, _amountForUser);
```

**Why it stops the exploit.** The harm is the 0.5 BOB penalty left in the surrogate while
`rewardTokenBalance` grows by 0.5 BOB that BobStaking never receives. The surrogate approved
BobStaking for an unlimited amount, so the new second `transferFrom` succeeds and moves the
penalty: the surrogate ends at 0 and BobStaking goes from 1000 to 1000.5 BOB, matching the 0.5 BOB
booked in `rewardTokenBalance`. The run's check that 0.5 BOB is stuck in the surrogate fails, so
it reverts with `penalty stuck in surrogate` and the whole run is rolled back.

**Provenance.** Pashov Audit Group's recommendation for C-01: add
`safeTransferFrom(surrogate, address(this), _amountForContract)` after the user transfer in the
delegated branch. The [report](https://github.com/pashov/audits/blob/master/team/md/BOB-Staking-security-review_2025-10-18.md)
marks the finding Resolved and lists fixes-review commit `44842c6` of `bob-collective/bob-staking`,
but that repository is not public, so the shipped code could not be checked. The patch adds the
recommended transfer in place; the synthetic token's plain `transferFrom` stands in for
`SafeERC20.safeTransferFrom`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63717-c-01-instantwithdraw-does-not-transfer-amountforcontract-lo.sol](patch/src/test/63717-c-01-instantwithdraw-does-not-transfer-amountforcontract-lo.sol);
[test/63717-c-01-instantwithdraw-does-not-transfer-amountforcontract-lo_patch.sol](test/63717-c-01-instantwithdraw-does-not-transfer-amountforcontract-lo_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_penalty_stuck_in_surrogate` (control, original code) | PASS: 0.5 BOB stuck in the surrogate, BobStaking balance unchanged, `rewardTokenBalance` 0.5 BOB |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `penalty stuck in surrogate`; the same steps run directly leave 0 in the surrogate and move the 0.5 BOB penalty to BobStaking, equal to `rewardTokenBalance` |
| `test_patched_instantWithdrawPaysUserAndBooksPenalty` (functionality) | PASS: a re-delegated staker (4 BOB) and a non-delegated staker (2 BOB) each get 50%; BobStaking holds the 3 BOB of penalties booked in `rewardTokenBalance` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed BobStaking. "Go to the fix" stops on the new `transferFrom` that moves
the penalty from the surrogate to BobStaking.

## Sources

- [AuditVault finding #63717](https://github.com/Auditware/AuditVault/blob/main/findings/63717-c-01-instantwithdraw-does-not-transfer-amountforcontract-lo.md)
- [Pashov BOB-Staking security review 2025-10-18](https://github.com/pashov/audits/blob/master/team/md/BOB-Staking-security-review_2025-10-18.md)
