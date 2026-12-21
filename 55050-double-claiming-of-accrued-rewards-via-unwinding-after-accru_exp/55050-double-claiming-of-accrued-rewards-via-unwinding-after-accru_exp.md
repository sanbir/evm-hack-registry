# infiniFi: unwinding in the same epoch takes 50 from Bob

> **Vulnerability classes:** vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55050-double-claiming-of-accrued-rewards-via-unwinding-after-accru.md -->
<!-- date: 2025-03 -->

## Key info

| | |
|---|---|
| **Protocol** | infiniFi |
| **Finding** | Spearbit, AuditVault 55050 |
| **Vulnerable code** | `Unwinding.balanceOf` |
| **Harm** | After taking 100 on the locking side, the user is also paid 50 of the 100 unwinding pot. Bob receives 50 instead of 100. The fixed balanceOf pays Bob 100. |
| **Chain** | local synthetic |

## TL;DR

`balanceOf` starts at `fromEpoch - 1`. A user who already earned the locking reward for epoch 5 can `startUnwinding` in that epoch and still be counted. The 100 pot is split with Bob.

## The vulnerable code

```solidity
        // @> VULN: fromEpoch - 1 includes the arrival epoch
        if (epoch < p.fromEpoch - 1) return 0;
```

## Root cause

The arrival epoch is included because the loop begins one epoch before `fromEpoch`. The user was already paid for that epoch on the locking side.

## Preconditions

Bob has been unwinding since epoch 1 with 100 shares. The user was allocated 100 of locking rewards for epoch 5.

## Attack walkthrough

1. Record the 100 locking allocation. See [output.txt](output.txt).
2. Seed Bob at epoch 1 and start unwinding in epoch 5.
3. `balanceOf` for epoch 5 returns 100 shares.
4. The 100 pot is split 50 and 50.
5. The arriving user receives 50.
6. Bob receives 50. The fixed module excludes the arrival epoch and pays Bob 100.

## Diagrams

```mermaid
flowchart TD
    A["Locking side already paid 100"] --> B["startUnwinding in epoch 5"]
    B["startUnwinding in epoch 5"] --> C["Walk begins at epoch 4"]
    C["Walk begins at epoch 4"] --> D["Pot of 100 is split"]
    D["Pot of 100 is split"] --> E["Bob receives 50 not 100"]
```

## Impact

Bob loses 50 of the epoch's unwinding rewards. Skipping the arrival epoch pays him the full 100.

## Remediation

Do not count a position for epochs at or before the epoch in which it started unwinding.

## Fix

**Count an unwinding position only after its fromEpoch.** `balanceOf` returns 0 for every epoch at or before `fromEpoch`. The previous bound started at `fromEpoch - 1`, so the call epoch was included. Storage layout and the constructor are unchanged. This is the exclusion infiniFi shipped in `UnwindingModule` ([source](https://github.com/InfiniFi-Labs/infinifi-protocol/blob/master/src/locking/UnwindingModule.sol#L130)): reward shares are added only when `epoch >= fromEpoch`, and `fromEpoch` is stored as the next epoch.

```diff
         if (skipArrival) {
             if (epoch <= p.fromEpoch) return 0;
         }
-        // @> VULN: fromEpoch - 1 includes the arrival epoch
-        if (epoch < p.fromEpoch - 1) return 0;
+        // Ineligible through fromEpoch; counting starts the following epoch.
+        if (epoch <= p.fromEpoch) return 0;
         return p.shares;
```

**Why it stops the exploit.** `run()` reads `balanceOf` for epoch 5 and requires 100 shares. That read is now 0, so `require` reverts with `counted` before `distribute`. The call pays 0 and the caller's reward-token balance stays 0. A later `distribute` of the same 100 pot pays the epoch-1 position 100 and the epoch-5 position 0.

**Provenance.** Spearbit 5.1.2 records the fix as `d683c30` on `InfiniFi-Labs/infinifi-contracts`. That repository is no longer public and the SHA is not in `infinifi-protocol` history. The shipped module stores `fromEpoch` as `nextEpoch` and credits shares only for `epoch >= fromEpoch`, so the call epoch is not paid. This model stores the call epoch in `fromEpoch`, and its control path already returned 0 for `epoch <= fromEpoch`. The patch makes that bound unconditional. The recommendation was to revise the `fromEpoch - 1` start; the sample was not copied verbatim because this file has no reward loop.

**Verified with Foundry.** The patched copy is
[patch/src/test/55050-double-claiming-of-accrued-rewards-via-unwinding-after-accru.sol](patch/src/test/55050-double-claiming-of-accrued-rewards-via-unwinding-after-accru.sol);
[test/55050-double-claiming-of-accrued-rewards-via-unwinding-after-accru_patch.sol](test/55050-double-claiming-of-accrued-rewards-via-unwinding-after-accru_patch.sol)
runs the same `Exploit` against it.

```bash
cd 55050-double-claiming-of-accrued-rewards-via-unwinding-after-accru_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_arrival_epoch_takes_50_from_bob` (control, original code) | PASS: caller receives 50 ether, Bob receives 50 ether |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `counted`; a direct distribute then pays Bob 100 ether and the caller 0 |
| `test_patched_countsFromTheFollowingEpoch` (functionality) | PASS: start-epoch balance is 0 and the next epoch is 100 ether; two earlier positions split epoch 5 50/50; epoch 6 splits 50/50 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `balanceOf`. "Go to the fix" stops on the `epoch <= fromEpoch` return.

## How to reproduce

```bash
cd 55050-double-claiming-of-accrued-rewards-via-unwinding-after-accru_exp
forge test -vv
```
