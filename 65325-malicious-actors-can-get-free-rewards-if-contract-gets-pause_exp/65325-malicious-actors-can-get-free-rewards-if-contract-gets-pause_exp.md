# Statusl: Attacker recovers their full staked principal via the paused-revert catch path while the S

> **Vulnerability classes:** vuln/theft · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65325-malicious-actors-can-get-free-rewards-if-contract-gets-pause.md -->

## Root cause

Attacker recovers their full staked principal via the paused-revert catch path while the StakeManager still counts the phantom stake, letting them drain 50 reward tokens from the pool for free at honest stakers' expense.

```solidity
                    revert StakeVault__FailedToLeave();
                }
            }
        } catch { // @> try/catch swallows StakeManager.leave() revert: vault returns staked tokens while the manager keeps counting the stake
            if (lockUntil <= block.timestamp) {
                depositedBalance = 0;
```

## Why it's exploitable here

Attacker recovers their full staked principal via the paused-revert catch path while the StakeManager still counts the phantom stake, letting them drain 50 reward tokens from the pool for free at honest stakers' expense.

## Attack path

```mermaid
flowchart TD
  S0["Owner stakes and locks tokens"]
  S1["Exit path returns principal"]
  S2["Catch swallows paused revert"]
  S3["Require lock period expired"]
  S4["Verify principal transfer"]
  H["Attacker recovers their full staked principal via the paused-revert ca"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L158** — Owner stakes and locks tokens: Setup: `stake()` locks the owner's tokens and registers the position with the StakeManager.
2. **L166** — Exit path returns principal: Setup: `leave()` is the exit that tries to unstake from the manager and send principal to a destination.
3. **L176** — Catch swallows paused revert: Root cause: on a paused-manager revert this `catch` returns principal but leaves the phantom stake the manager still counts, so the attacker keeps free rewards.
4. **L177** — Require lock period expired: Only proceeds to return funds once the lock has elapsed (`lockUntil <= block.timestamp`).
5. **L180** — Verify principal transfer: Checks the principal transfer to the destination actually succeeded.
6. **L203** — Declare NotOwner error: Setup: declares the `StakeVault__NotOwner` custom error.
7. **L207** — Owner-only access guard: Setup: restricts vault actions to the owner via a `msg.sender != owner` check.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 65325-malicious-actors-can-get-free-rewards-if-contract-gets-pause_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Attacker recovers their full staked principal via the paused-revert catch path while the StakeManager still counts the phantom stake, lettin**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Let a vault leave the StakeManager while it is paused.** `StakeManager.leave()` no longer
reverts when the manager is paused, so the `try stakeManager.leave()` in `StakeVault.leave()`
always succeeds and the manager clears the vault's stake in the same call that returns the
principal. This is the fix StatusL2 shipped
([commit d813449](https://github.com/status-im/status-network-monorepo/commit/d8134493d8cc9f86f36744cf308c3c8a18a09c7f),
verified by Cyfrin). `StakeVault` (including its `try`/`catch`), the storage layout and the
external interface are unchanged; the only change is in the PoC's `StakeManager` double.

```diff
-    /// @dev A vault unstakes. Reverts while paused — this is the revert that
-    ///      StakeVault.leave()'s try/catch swallows.
+    /// @dev A vault unstakes. Works even while paused, so a vault can always leave
+    ///      and its stake is always cleared when its tokens are returned.
     function leave() external {
-        if (paused) revert StakeManager__Paused();
+        // FIX: no pause check (StatusL2 d813449 dropped `whenNotPaused` from leave())
         staked[msg.sender] = 0;
     }
```

**Why it stops the exploit.** The attack needs `stakeManager.leave()` to revert so that
`StakeVault.leave()` falls into the `catch` branch, which returns the 1000 staked tokens while the
manager keeps recording the stake. With the fix the paused manager's `leave()` returns normally and
sets `staked[vault]` to 0, so execution stays in the `try` branch. The owner still gets their own
1000 tokens back, but the follow-up `redeemRewards()` pays 5% of 0: no reward tokens leave the
1000-token pool, and `Exploit.run()` reverts on its own check `require(attackerRewardStolen > 0, "no free rewards")`.

**Provenance.** Cyfrin's recommendation was to remove the `try`/`catch` from `StakeVault.leave()`.
StatusL2 kept the `try`/`catch` and instead removed `whenNotPaused` from `StakeManager.leave()`,
which now only unstakes and deletes the vault's data without settling rewards (a vault that leaves
while paused forfeits unsettled rewards). The patch follows the shipped fix. In this PoC
`StakeManager` is a minimal double whose `leave()` already pays no rewards and only clears
`staked[vault]`, so removing its pause check is the whole change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65325-malicious-actors-can-get-free-rewards-if-contract-gets-pause.sol](patch/src/test/65325-malicious-actors-can-get-free-rewards-if-contract-gets-pause.sol);
[test/65325-malicious-actors-can-get-free-rewards-if-contract-gets-pause_patch.sol](test/65325-malicious-actors-can-get-free-rewards-if-contract-gets-pause_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pausedLeaveGivesFreeRewards` (control, original code) | PASS: principal of 1000 returned, 50 reward tokens taken, manager still records a stake of 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no free rewards`; stake cleared on the paused leave, 0 rewards paid, pool keeps 1000 |
| `test_patched_stakeEarnsAndLeaveStillWorks` (functionality) | PASS: a live stake of 1000 earns 50; `leave()` clears the stake, returns the principal, nothing paid afterwards |
| `test_patched_pausedLeaveRespectsLock` (functionality) | PASS: leaving a locked vault while paused clears the stake but keeps the 1000 tokens in the vault |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on `try stakeManager.leave()`, which now
returns normally on the paused manager, so the `catch` branch is never entered.
