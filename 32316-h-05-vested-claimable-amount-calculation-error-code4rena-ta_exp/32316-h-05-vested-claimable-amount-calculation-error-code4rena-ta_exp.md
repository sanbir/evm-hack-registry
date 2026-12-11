# Tapioca vesting — `_vested` pays 549 where the cap is 500

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/32316-h-05-vested-claimable-amount-calculation-error-code4rena-ta.md -->
<!-- date: 2024-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Tapioca DAO |
| **Finding** | Code4rena 2024-02 H-05, AuditVault 32316 |
| **Vulnerable code** | `Vesting._vested` |
| **Harm** | Claimed 549 TAP. Fair cap is 500. The user is paid 49 too much. |
| **Chain** | local synthetic |

## TL;DR

`_vested` treats the schedule as fully vested only when `block.timestamp >= start + duration`. The linear term then subtracts `__initialUnlockTimeOffset` from `start`, so it can exceed `totalAmount` while the full-vest check is still false. With the report's numbers — total 500, duration 1000, offset 100, start 1000, timestamp 1999 — the claim pays 549. The corrected check, `timestamp >= start - offset + duration`, returns 500. The control pays 500 and leaves the extra 49 unclaimed.

## The vulnerable code

```solidity
// @> VULN: fully-vested check ignores __initialUnlockTimeOffset, so the product can exceed _totalAmount
if (block.timestamp >= _start + _duration) return _totalAmount;

_start = _start - __initialUnlockTimeOffset;
return (_totalAmount * (block.timestamp - _start)) / _duration;
```

At timestamp 1999 the comparison is `1999 >= 2000`, which is false. `start` becomes 900. `500 * 1099 / 1000` is 549.

## Root cause

The offset is applied to the numerator and not to the cap. The schedule is therefore allowed to pay more than `totalAmount` for the last `offset` seconds before `start + duration`.

## Preconditions

`cliff` is 0. `totalAmount` is 500, `start` is 1000, `duration` is 1000, and `__initialUnlockTimeOffset` is 100. The block timestamp is 1999, set once for the block. `run()` does not warp. The vesting contract holds 549 TAP so the over-cap transfer can succeed.

## Attack walkthrough

1. The user calls `claim` at timestamp 1999.
2. The full-vest check does not fire.
3. The linear product returns 549, and that amount is transferred.
4. The corrected formula on the same inputs returns 500.
5. Claimed is 549. Fair is 500. The difference is 49.

The control moves the offset into the full-vest comparison. `1999 >= 1900`, so `_vested` returns 500. The user receives 500 and 49 TAP stays in the vesting contract.

## Diagrams

```mermaid
flowchart TD
    A["total 500, start 1000, duration 1000, offset 100, timestamp 1999"] --> B["VULN: 1999 >= 2000 is false, so the cap is skipped"]
    B --> C["start becomes 900"]
    C --> D["500 times 1099 over 1000 equals 549"]
    D --> E["User is paid 549"]
    E --> F["Fair cap is 500, so 49 TAP is an overpay"]
```

## Impact

The user receives 549 TAP against a fair vested amount of 500. The extra 49 is taken from the vesting balance.

## Remediation

```solidity
if (block.timestamp >= _start - __initialUnlockTimeOffset + _duration) return _totalAmount;
```

## Fix

**Subtract the initial unlock offset from the fully-vested bound.** The fully-vested check in
`_vested` compares the timestamp with `_start - __initialUnlockTimeOffset + _duration`, the same
shifted start the linear term already uses. That is the only change: the storage layout, the
interface and the linear formula are as before. This is the fix Tapioca shipped
([commit 4651c7d, "fix(C4#111): vested amount calculation"](https://github.com/hats-finance/Tapioca-0xe0b920d38a0900af3bab7ff0ca0af554129f54ad/commit/4651c7df6f262716b179bdc33a2c04955439391d)).

```diff
         if (_cliff > 0) {
             _start = _start + _cliff;
             if (block.timestamp < _start) return 0;
         }
 
-        // @> VULN: fully-vested check ignores __initialUnlockTimeOffset, so the product can exceed _totalAmount
-        if (block.timestamp >= _start + _duration) return _totalAmount;
+        // FIX: the fully-vested bound includes __initialUnlockTimeOffset, so the product never exceeds _totalAmount
+        if (block.timestamp >= _start - __initialUnlockTimeOffset + _duration) return _totalAmount;
 
         _start = _start - __initialUnlockTimeOffset;
         return (_totalAmount * (block.timestamp - _start)) / _duration;
```

**Why it stops the exploit.** The linear term vests from `start - offset` = 900, so it reaches the
500 total at 900 + 1000 = 1900. The fixed check caps the schedule at that same point: at timestamp
1999, `1999 >= 1900` is true and `_vested` returns 500 instead of computing `500 * 1099 / 1000 = 549`.
The claim pays 500, the run's check that it was paid 549 (`require(claimed == CLAIMED)`) reverts
with `claimed`, and the whole run is rolled back: no TAP is minted and the claimant holds 0. On the
same state built by hand (549 TAP in the vesting contract), the claim pays 500 and 49 TAP stays in
the contract.

**Provenance.** The warden's recommended mitigation, which Tapioca confirmed and fixed (the sponsor
linked tap-token PR #175, which is not publicly reachable). The shipped change is commit 4651c7d in
the tap-token snapshot Tapioca published for its later Hats audit; it changes only this check in
`contracts/tokens/Vesting.sol`, exactly as above.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/32316-h-05-vested-claimable-amount-calculation-error-code4rena-ta.sol](patch/src/test/32316-h-05-vested-claimable-amount-calculation-error-code4rena-ta.sol);
[test/32316-h-05-vested-claimable-amount-calculation-error-code4rena-ta_patch.sol](test/32316-h-05-vested-claimable-amount-calculation-error-code4rena-ta_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_claimed_549_fair_500` (control, original code) | PASS: claimed 549, fair 500, overpay 49 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `claimed`; claimant holds 0 TAP; on the same 549-TAP state the claim pays 500 and 49 stays in the contract |
| `test_patched_scheduleVestsLinearlyUpToTotal` (functionality) | PASS: 0 at 900, 50 at 1000 (initial unlock), 250 at 1400, 499 at 1899, 500 from 1900 on; never above 500 and never decreasing from 900 to 2100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the fully-vested check, which now
returns the 500 total at timestamp 1999.

## How to reproduce

```bash
cd 32316-h-05-vested-claimable-amount-calculation-error-code4rena-ta_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/32316-h-05-vested-claimable-amount-calculation-error-code4rena-ta.md
- Code4rena report: https://code4rena.com/reports/2024-02-tapioca
- Fix PR: https://github.com/Tapioca-DAO/tap-token/pull/175
