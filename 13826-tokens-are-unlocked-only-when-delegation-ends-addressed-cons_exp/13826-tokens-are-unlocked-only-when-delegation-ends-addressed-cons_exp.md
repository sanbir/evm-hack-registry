# 1,000 SKL stays unclaimable after 600 is delegated for 90 days

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/wrong-condition
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/13826-tokens-are-unlocked-only-when-delegation-ends-addressed-cons.md -->
<!-- date: 2020-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000 SKL cannot be claimed. The control pays that 1,000 once half has been delegated for 90 days |
| **Vulnerable contract** | `BuggyState.delegatePurchased` (reduction of `TokenState` purchased-delegation handling) |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · timestamp 8000000 · 2020-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Unlock requires `totalDelegated >= purchased` inside the delegation callback and never checks the 90-day rule |

## TL;DR

After 90 days with at least half of the purchased tokens delegated, the purchased balance should unlock. The code only unlocks inside the delegation callback, and only when `totalDelegated >= purchased`. A holder who bought 1,000 SKL and delegated 600 never takes that branch. `unlocked` stays 0 and `claim` reverts. The same numbers on the fixed state, at timestamp 8,000,000, unlock the 1,000 and the claim pays it.

## Background

ConsenSys Diligence reviewed the SKALE token in January 2020. Purchased tokens are locked. The legal unlock is time plus a delegation ratio, not "the holder has delegated every purchased token, and only at the moment of that delegation." `TokenState` lines 258–264 add the delegation amount and call `purchasedToUnlocked` only when the running total covers the whole purchased balance. Nothing revisits that decision after 90 days.

## The vulnerable code

```solidity
totalDelegated[holder] += amount;
// @> VULN: no 90-day check; unlock only if delegated >= every purchased token, so 600 of 1000 stays locked
emit Checked(totalDelegated[holder], purchased[holder]);
if (totalDelegated[holder] >= purchased[holder]) {
    unlocked[holder] = purchased[holder];
}
```

600 is not greater than or equal to 1,000, so the body does not run. The audited condition is `_totalDelegated[holder] >= _purchased[holder]`.

## Root cause

The unlock predicate is the wrong one, and it is only evaluated when a purchased delegation is recorded. A later block where 90 days have elapsed does not get a second look. Half delegated is enough under the stated rule and is not enough under this `if`.

## Preconditions

- `purchased` is 1,000 SKL. `totalDelegated` becomes 600 SKL.
- The replay timestamp is 8,000,000, which is past 90 days (7,776,000 seconds). Delegation is treated as having started at timestamp 0. `run()` does not warp.
- The buggy state has no other unlock entry point. `claim` requires `unlocked > 0`.

## Attack walkthrough

1. The holder buys 1,000 and delegates 600. The comparison does not unlock. `unlocked` is 0.
2. `claim` reverts. `buggyClaimed` is 0 ([output.txt:7](output.txt)). The holder token balance is still 0.
3. The fixed state checks `block.timestamp >= 90 days` and `totalDelegated * 2 >= purchased`. Both hold. `claim` pays 1000000000000000000000 ([output.txt:9](output.txt)).
4. `[PASS]` ([output.txt:4](output.txt)).

## Diagrams

```mermaid
flowchart TD
    Buy["Holder purchased 1000 SKL and delegated 600"] --> Cmp["Unlock only if delegated >= purchased"]
    Cmp --> Stay["600 is below 1000 so unlocked stays 0"]
    Stay --> Fail["Claim reverts and the 1000 is unclaimable"]
    Fail --> Rule["90 days have passed and half is delegated"]
    Rule --> Pay["Control unlocks and pays the 1000"]
```

## Impact

The holder cannot claim the 1,000 SKL even though more than half has been delegated and the 90-day window is over. The fixed check pays exactly that 1,000. The tokens are not stolen by a third party. They are stuck behind the wrong predicate.

## Remediation

Unlock from the time and ratio rule, not only from `totalDelegated >= purchased` at delegation time. A later call, or the transfer path, should set `unlocked = purchased` when `block.timestamp` is at least 90 days after the delegation that crossed half of `purchased`.

```diff
- if (totalDelegated[holder] >= purchased[holder]) {
-     unlocked[holder] = purchased[holder];
- }
+ if (block.timestamp >= 90 days && totalDelegated[holder] * 2 >= purchased[holder]) {
+     unlocked[holder] = purchased[holder];
+ }
```

## Fix

**Unlock on claim once 90 days have passed and half is delegated.** `delegatePurchased` only
records the delegated amount; the `totalDelegated >= purchased` unlock is removed. `claim` now
applies the legal rule each time it runs: when `block.timestamp >= 90 days` and
`totalDelegated * 2 >= purchased`, it unlocks the full purchased amount and deletes the lock
(`purchased` and the `totalDelegated` counter go to 0). The storage layout and the interface are
unchanged. This is the model SKALE shipped in
[skalenetwork/skale-manager#92](https://github.com/skalenetwork/skale-manager/pull/92), the PR the
audit marks as addressing the issue.

```diff
     function delegatePurchased(address holder, uint256 amount) external {
         totalDelegated[holder] += amount;
-        // @> VULN: no 90-day check; unlock only if delegated >= every purchased token, so 600 of 1000 stays locked
+        // FIX: no unlock decision here any more; claim() re-checks the 90-day half-delegation rule each time
         emit Checked(totalDelegated[holder], purchased[holder]);
-        if (totalDelegated[holder] >= purchased[holder]) {
-            unlocked[holder] = purchased[holder];
-        }
     }
 
     function claim(address holder) external returns (uint256 amount) {
+        if (block.timestamp >= 90 days && totalDelegated[holder] * 2 >= purchased[holder]) { // FIX: legal unlock rule
+            unlocked[holder] = purchased[holder];
+            purchased[holder] = 0; // FIX: the lock is deleted once unlocked
+            totalDelegated[holder] = 0;
+        }
         amount = unlocked[holder];
         require(amount > 0, "locked");
         unlocked[holder] = 0;
```

**Why it stops the exploit.** The harm is the frozen balance: 1,000 SKL purchased, 600 delegated,
the timestamp (8,000,000) past 90 days (7,776,000), and `claim` still reverts with `locked`. With
the fix the unlock decision no longer depends on the delegation covering every purchased token at
the moment it is recorded. `claim` checks 8,000,000 >= 7,776,000 and 1,200 >= 1,000, unlocks the
1,000 SKL and pays it to the holder. The run's assertion that the buggy claim fails
(`require(!buggyClaimed)`) therefore reverts with `buggy claim` and the run is rolled back.
Re-running the same state, `claim` pays 1,000 SKL and a second claim reverts with `locked`.

**Provenance.** ConsenSys Diligence only recommended implementing the lock according to the legal
requirement. SKALE fixed it in PR #92 (merge commit `18f67d22`), which moved the launch lock into
`TokenLaunchLocker`: `handleDelegationAdd` only records the delegated amount and its month, and
`calculateLockedAmount`, run whenever the token checks a holder's locked balance, unlocks when
`delegated * 2 >= locked` and `month + 3 <= currentMonth`, then deletes the lock and the delegated
counter. The patch applies that model to this reduction: the check moves from `delegatePurchased`
to `claim`, and the reduction's own clock (90 days from timestamp 0, the rule the PoC's
`FixedState` control uses) stands in for three months counted from the delegation month. The
Remediation diff above keeps the check inside `delegatePurchased`, so it is still evaluated only
when a delegation is recorded; a holder who reaches half before day 90 would stay locked. The patch
evaluates it on every claim instead, as SKALE's code does.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/13826-tokens-are-unlocked-only-when-delegation-ends-addressed-cons.sol](patch/src/test/13826-tokens-are-unlocked-only-when-delegation-ends-addressed-cons.sol);
[test/13826-tokens-are-unlocked-only-when-delegation-ends-addressed-cons_patch.sol](test/13826-tokens-are-unlocked-only-when-delegation-ends-addressed-cons_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_half_delegated_stays_locked_until_control_unlocks` (control, original code) | PASS: buggy claim 0, control pays 1000000000000000000000 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `buggy claim`; on the same state `claim` pays the holder 1000000000000000000000 and a second claim reverts with `locked` |
| `test_patched_unlockFollowsNinetyDayHalfRule` (functionality) | PASS: fully delegated before day 90 stays locked, unlocks at exactly 90 days; 499 of 1,000 stays locked, a later delegation to exactly 500 unlocks on the next claim |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed state. "Go to the fix" stops on the new check at the top of `claim`.

## How to reproduce

```bash
cd 13826-tokens-are-unlocked-only-when-delegation-ends-addressed-cons_exp
forge test -vv
```

The Foundry test warps to timestamp 8000000 before `run()`. `run()` does not warp.

## Sources

- AuditVault finding: [13826-tokens-are-unlocked-only-when-delegation-ends-addressed-cons](https://github.com/Auditware/AuditVault/blob/main/findings/13826-tokens-are-unlocked-only-when-delegation-ends-addressed-cons.md)
- ConsenSys Diligence, SKALE token, January 2020: https://consensys.net/diligence/audits/2020/01/skale-token/
- `TokenState.sol` lines 258–264 as quoted in the finding
- Fix discussed in https://github.com/skalenetwork/skale-manager/pull/92
