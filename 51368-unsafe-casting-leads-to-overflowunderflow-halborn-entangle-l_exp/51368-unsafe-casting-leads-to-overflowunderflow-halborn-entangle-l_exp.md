# Entangle: withdrawLP(uint256.max) casts to -1 and pays the whole pool

> **Vulnerability classes:** vuln/arithmetic

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` - no fork and no RPC.
> PoC: [test/51368-unsafe-casting-leads-to-overflowunderflow-halborn-entangle-l_exp.sol](test/51368-unsafe-casting-leads-to-overflowunderflow-halborn-entangle-l_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/51368-unsafe-casting-leads-to-overflowunderflow-halborn-entangle-l.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000 ether of another depositor's LP |
| **Protocol** | Entangle Trillion MasterChef |
| **Bug class** | Unsafe uint256 to int128 cast |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/51368-unsafe-casting-leads-to-overflowunderflow-halborn-entangle-l.md) |
| **Report** | [Halborn, Entangle Trillion](https://www.halborn.com/audits/entangle-labs/entangle-trillion) |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

`withdrawLP` casts the amount with `int128(int256(amount))`. `uint256.max`, the value in the published PoC, becomes `-1`. A negative amount pays `totalLp` to the caller, so the chef balance goes to 0. The caller deposited 1 ether and a second depositor deposited 1,000 ether. The caller receives both. `SafeCast` reverts on the same input and the 1,000 ether stays.

## The vulnerable code

```solidity
// @> VULN: uint256.max truncates through int256 to int128(-1)
int256 casted = int256(int128(int256(amount)));
uint256 pay = casted < 0 ? poolBefore : uint256(casted);
```

## Root cause

`reinvest` and `withdraw` convert `uint256` amounts to `int128` with no range check. `uint256.max` does not fit in `int128`. The conversion wraps to `-1`. The withdraw path treats that negative value as 'pay the pool', which is why the published test sees the chef LP balance fall to 0.

## Preconditions

- `withdrawLP` is callable by a depositor. No admin role is required.
- Attacker has deposited 1 ether of LP. Another account has deposited 1,000 ether.
- The amount argument is `type(uint256).max`, the literal in the Halborn PoC.

## Attack walkthrough

1. Snapshot totalLp at 1,001 ether.
2. Cast uint256.max to int128. The result is -1.
3. Because the cast is negative, set the payout to the full pool.
4. Set totalLp to 0.
5. Transfer 1,001 ether to the caller. 1,000 ether of it is not their deposit.

## Diagrams

```mermaid
flowchart TD
  A["withdrawLP amount is uint256.max"] --> B["VULN: int128 cast is -1"]
  B --> C["Negative amount pays totalLp"]
  C --> D["Chef LP balance becomes 0"]
  D --> E["Caller receives the other 1000 ether"]
```

## Impact

The other depositor's 1,000 ether of LP is transferred to the caller. Their deposit record is still 1,000 ether and the chef balance is 0, so the tokens are gone. The SafeCast control reverts and that 1,000 ether remains in the chef.

## Remediation

Use OpenZeppelin `SafeCast` (the note's fix) so a value above `int128` max reverts before the payout is computed. Cap the payout at `deposits[msg.sender]`.

## Fix

**Reject withdrawLP amounts that do not fit in int128.** `withdrawLP` now requires `amount <= int128.max` before the `int128` cast. Storage layout and the external interface are unchanged. This is the SafeCast check Halborn recommended and Entangle shipped ([AuditVault finding 51368](https://github.com/Auditware/AuditVault/blob/main/findings/51368-unsafe-casting-leads-to-overflowunderflow-halborn-entangle-l.md); remediation commit `5166bd961d55bf9b27c23ef895231263eb771814`).

```diff
         uint256 poolBefore = totalLp; // S:before
-        // @> VULN: uint256.max truncates through int256 to int128(-1)
-        int256 casted = int256(int128(int256(amount))); // S:vuln
+        // FIX: SafeCast - amounts above int128.max revert instead of wrapping to a negative
+        require(amount <= uint256(uint128(type(int128).max)), "SafeCast");
+        int256 casted = int256(int128(int256(amount))); // S:cast
```

**Why it stops the exploit.** The attack calls `withdrawLP(type(uint256).max, ...)`. That value is larger than `int128.max` (`2^127-1`), so the new check reverts with `SafeCast` before the cast can produce `-1`. The negative-amount branch never runs, `totalLp` stays 1,001 ether, and the other depositor's 1,000 ether stays in the chef. A withdraw of 2 ether after a 5 ether deposit still pays 2 ether and leaves 3 ether recorded.

**Provenance.** Halborn recommended OpenZeppelin `SafeCast`. The finding records that Entangle solved the issue by using SafeCast on the codebase. The GitHub repository named in the remediation hash and the Halborn report page are no longer public, so the live finding is the source for that shipped fix. The patch inlines the same `int128` bound rather than importing the library, matching the PoC's existing `MasterChefFixed` control, which was left unchanged. The write-up Remediation also says to cap the payout at `deposits[msg.sender]`; that cap already runs when the cast is non-negative, and SafeCast is what stops `uint256.max` from becoming `-1` and skipping it.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/51368-unsafe-casting-leads-to-overflowunderflow-halborn-entangle-l.sol](patch/src/test/51368-unsafe-casting-leads-to-overflowunderflow-halborn-entangle-l.sol); [test/51368-unsafe-casting-leads-to-overflowunderflow-halborn-entangle-l_patch.sol](test/51368-unsafe-casting-leads-to-overflowunderflow-halborn-entangle-l_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_maxUintCastPaysTheWholePool` (control, original code) | PASS: `uint256.max` casts to `-1`, chef `totalLp` is 0, 1,000 ether of victim LP goes to the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `SafeCast`; chef still holds 1,001 ether, victim deposit 1,000 ether, sink 0 |
| `test_patched_honestWithdrawReturnsOwnLp` (withdraw still works) | PASS: 5 ether deposited, 2 ether withdrawn, 3 ether remains, victim's 1,000 ether untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed chef. "Go to the fix" stops on the SafeCast check that now reverts.

## How to reproduce

```bash
cd 51368-unsafe-casting-leads-to-overflowunderflow-halborn-entangle-l_exp
forge test -vv
```

`run()` is the harm path. The control test uses the corrected comparison or guard and does not produce the loss number.
