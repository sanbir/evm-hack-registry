# DefiApp: on-behalf stake pushes dust locks until the victim's withdraw runs out of gas

> **Vulnerability classes:** vuln/dos/unbounded-loop · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53446-malicious-user-can-flood-a-user-s-staked-locks-array-and-pre.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 LP plus 250 dust units stuck in MFD |
| **Vulnerable contract** | `MFD.stake` / `handleWithdrawOrRelockLogic` |
| **Attacker EOA** | `0x5344600000000000000000000000000000000001` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `withdrawExpiredLocks` walks `userLocks.length` with no cap |

## TL;DR

`stake` pushes a `StakedLock` for any address. `withdrawExpiredLocks` then walks the whole array. After one real 100 LP lock and 250 one-wei locks, that walk costs more than a 350,000 gas cap that still fits a single lock. The victim's call reverts and the tokens stay in MFD. Capping the array at one lock lets the same cap return the 100 LP.

## Background

Cantina's February 2025 Defi App competition, reported by pineneedles. `MFDBase.stake` stakes on behalf of another user, and every withdraw path passes `userLocks[msg.sender].length` into `MFDLogic.handleWithdrawOrRelockLogic`. The team capped the array in commit `e040e481`.

## The vulnerable code

```solidity
userLocks[onBehalf].push(StakedLock({amount: amount, unlockTime: 1}));
return handleWithdrawOrRelockLogic(msg.sender, false, userLocks[msg.sender].length);
// @> VULN: limit is userLocks.length, so the dust entries are walked before any token is sent
for (uint256 i = 0; i < limit; i++) {
    StakedLock memory lock = userLocks[user][i];
}
```

## Root cause

The on-behalf push has no length limit, and the withdraw uses that length as the loop bound.

## Preconditions

- `stake(onBehalf, amount)` is permissionless.
- Locks are already expired. `unlockTime` is 1 and the block time is later.
- The victim withdraws with a gas cap that covers one lock and not 251.

## Attack walkthrough

1. Stake 100 LP for the victim. The push is uncapped.
2. Push 250 one-wei locks onto the same array.
3. The victim calls `withdrawExpiredLocks` with a 350,000 gas stipend.
4. The handler starts at index 0 and reads every lock plus a fresh slot. The call runs out of gas before the transfer.
5. MFD still holds 100 LP plus 250 wei. The victim's balance is 0.
6. A one-lock withdraw under the same cap succeeds. The fixed contract reverts the second `stake`.

## Diagrams

```mermaid
flowchart TD
    A["Stake 100 LP for the victim"] --> B["Push 250 dust locks on behalf"]
    B --> C["Withdraw is called with a 350,000 gas cap"]
    C --> D["VULN walks every lock"]
    D --> E["The call runs out of gas"]
    E --> F["100 LP stays in MFD"]
```

## Fix

**Cap each user's staked-locks array so a flood cannot grow it.** `stake` now always
requires `userLocks[onBehalf].length` to stay below a bound. A constructor `maxLocks` of
`0` no longer means unlimited: it is treated as `1`, the same cap this PoC's control
already used. Storage layout and the external interface are unchanged.

```diff
     function stake(address onBehalf, uint256 amount) external {
-        if (maxLocks != 0) {
-            require(userLocks[onBehalf].length < maxLocks, "cap");
-        }
+        uint256 cap = maxLocks == 0 ? 1 : maxLocks; // FIX: bound userLocks; 0 is no longer unlimited
+        require(userLocks[onBehalf].length < cap, "cap");
+        // FIX: a second lock on the same user reverts with "cap"
         require(token.transferFrom(msg.sender, address(this), amount), "pull");
         userLocks[onBehalf].push(StakedLock({amount: amount, unlockTime: 1}));
         unlockedOf[onBehalf] += amount;
     }
```

**Why it stops the exploit.** The attack stakes 100 LP for the victim, then pushes 250
one-wei locks onto the same array. With the cap, the first of those dust stakes sees
`length` 1 and reverts with `cap`. The array never reaches 251, `withdrawExpiredLocks`
is never gas-starved, and `run()` reverts. After the revert MFD holds 0 LP and the
victim's lock count is 0. An honest user can still stake once and withdraw the 100 LP
under the same 350,000 gas cap.

**Provenance.** Cantina finding 3.1.4 recommends an upper bound on `StakedLock` entries
in `userLocks` ([report](https://cdn.cantina.xyz/reports/cantina_competition_defi_app_february2025.pdf)).
The report records DeFi App as fixed in commit `e040e481`. That commit is not in a
public repository (`github.com/defi-app` has no contracts repo; the Cantina competition
repo is the pre-fix snapshot, whose `stakeLogic` has no length check), and the live
staker address is not in the protocol docs, so the shipped source could not be
inspected. This patch applies the recommendation to the reduction. The PoC already
modelled the cap behind `if (maxLocks != 0)` and deployed the exploit with `maxLocks =
0`; the patched `stake` always enforces a bound and treats `0` as `1`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/53446-malicious-user-can-flood-a-user-s-staked-locks-array-and-pre.sol](patch/src/test/53446-malicious-user-can-flood-a-user-s-staked-locks-array-and-pre.sol);
[test/53446-malicious-user-can-flood-a-user-s-staked-locks-array-and-pre_patch.sol](test/53446-malicious-user-can-flood-a-user-s-staked-locks-array-and-pre_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_flooded_locks_make_withdraw_exceed_the_cap` (control, original code) | PASS: 251 locks, gas-capped withdraw reverts, 100 LP plus 250 dust units stay in MFD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `cap`; MFD holds 0 LP and the victim lock count is 0 |
| `test_patched_stakeAndWithdrawStillWork` (functionality) | PASS: one 100 LP stake succeeds, a second stake reverts `cap`, withdraw under 350,000 gas returns 100 LP |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed MFD. "Go to the fix" stops on the second `stake` whose length
check reverts with `cap`.
