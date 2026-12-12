# Subsquid: workers withdraw their bond without deregistering

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Subsquid-security-review.md -->

## Root cause

A worker registers and immediately withdraws its bond without ever calling deregister() and without serving the lock period, because withdraw only checks `block.number >= deregisteredAt + lockPeriod()` and deregisteredAt is still 0; the worker is never removed from activeWorkerIds, so each cycle plants a dangling ghost entry (unbounded-loop / DoS vector) at zero net cost while the full bond is returned

```solidity
        uint256 workerId = workerIds[peerId];
        require(workerId != 0, "Worker not registered");
        Worker storage worker = workers[workerId];
        require(!isWorkerActive(worker), "Worker is active");
        require(worker.creator == msg.sender, "Not worker creator");
        require(block.number >= worker.deregisteredAt + lockPeriod(), "Worker is locked"); // @> VULN (this line)
```

## Why it's exploitable here

A worker registers and immediately withdraws its bond without ever calling deregister() and without serving the lock period, because withdraw only checks `block.number >= deregisteredAt + lockPeriod()` and deregisteredAt is still 0; the worker is never removed from activeWorkerIds, so each cycle plants a dangling ghost entry (unbounded-loop / DoS vector) at zero net cost while the full bond is returned

## Attack path

```mermaid
flowchart TD
  S0["Setup: deregister event declared"]
  S1["Setup: epoch boundary helper"]
  S2["Setup: worker-active predicate"]
  S3["Setup: worker registers a bond"]
  S4["Withdraw requires only active worker"]
  H["A worker registers and immediately withdraws its bond withou"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L112** — Setup: deregister event declared: Setup: the registry emits WorkerDeregistered on a proper exit — the path this attack skips entirely.
2. **L132** — Setup: epoch boundary helper: Setup: registration timestamps are snapped forward to the next epoch boundary.
3. **L144** — Setup: worker-active predicate: Setup: a worker counts as active once its registration epoch has started.
4. **L158** — Setup: worker registers a bond: Setup: the attacker registers a worker, locking a bond and joining activeWorkerIds.
5. **L174** — Withdraw requires only active worker: withdraw checks the worker is active but never requires that it was actually deregistered first.
6. **L206** — Bond returned without deregister: Root cause: the lock check reads deregisteredAt (still 0) so it passes at once; the worker struct is deleted and the bond returned though it never deregistered.
7. **L208** — Ghost entry left in active set: The bond is transferred back but the worker is never removed from activeWorkerIds, planting a dangling entry that bloats every iteration.

## Fix

**Require a deregistration before a worker can withdraw its bond.** `withdraw()` now also
checks `worker.deregisteredAt > 0`, so the lock-period check can no longer pass with the default
`deregisteredAt == 0`. Only that one `require` line changes; storage layout, the external
interface and `register()`/`deregister()` are untouched. This is the check Subsquid shipped in
the fixes-review commit
[4bcd8ee](https://github.com/subsquid/subsquid-network-contracts/blob/4bcd8ee2f8de17d0877bba876574309fcaf227e1/packages/contracts/src/WorkerRegistration.sol#L124).

```diff
         Worker storage worker = workers[workerId];
         require(!isWorkerActive(worker), "Worker is active");
         require(worker.creator == msg.sender, "Not worker creator");
-        require(block.number >= worker.deregisteredAt + lockPeriod(), "Worker is locked"); // @> VULN: deregisteredAt==0 when deregister was skipped, so the lock check is trivially satisfied and the worker is never removed from activeWorkerIds
+        require(worker.deregisteredAt > 0 && block.number >= worker.deregisteredAt + lockPeriod(), "Worker is locked"); // FIX: only a deregistered worker that served the lock period can withdraw
 
         uint256 bond = worker.bond;
         delete workers[workerId];
```

**Why it stops the exploit.** The attack registers a worker and withdraws it in the same block,
while the worker is not yet active and has never called `deregister()`. On the original code the
lock check reduces to `block.number >= 0 + lockPeriod()` (block 176,329,477 >= 100), so the bond
comes back and the worker id stays in `activeWorkerIds`: five cycles leave 5 ghost entries at zero
net cost. With the fix the first `withdraw()` reverts with `Worker is locked`; the revert unwinds
the whole `run()`, so no worker stays registered, `activeWorkerIds` is empty, the registry holds
no bond and 0 GHOSTWRK (instead of 500,000) is recorded on the sink. The only way out is now the
intended one: `deregister()` (which removes the worker from `activeWorkerIds`), then the lock period.

**Provenance.** Pashov Audit Group's report names
[4bcd8ee](https://github.com/subsquid/subsquid-network-contracts/tree/4bcd8ee2f8de17d0877bba876574309fcaf227e1)
as the fixes-review commit; its `withdraw()` has exactly this `require`, which matches the audit's
recommendation (`worker.deregisteredAt != 0`). The same commit also turned `activeWorkerIds` into
an `EnumerableSet` and moved the removal from `deregister()` to `withdraw()`; that change belongs to
the unbounded-loop finding and is not part of this patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58247-h-03-workers-could-withdraw-without-deregister-and-waiting-f.sol](patch/src/test/58247-h-03-workers-could-withdraw-without-deregister-and-waiting-f.sol);
[test/58247-h-03-workers-could-withdraw-without-deregister-and-waiting-f_patch.sol](test/58247-h-03-workers-could-withdraw-without-deregister-and-waiting-f_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_immediateWithdraw_leavesGhostActiveWorkers` (control, original code) | PASS: net cost 0, 5 ghost entries left in `activeWorkerIds`, 500,000 GHOSTWRK on the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Worker is locked`; 0 active entries, 0 workers registered, registry holds 0 tSQD, 0 GHOSTWRK on the sink |
| `test_patched_deregisterThenWithdrawAfterLock` (exit flow still works) | PASS: immediate withdraw reverts; after `deregister()` the list is empty, withdraw reverts while active and inside the lock, then returns the full 100,000 tSQD bond |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed registry. "Go to the fix" stops on the `require` in `withdraw()`
that now reverts for the first, never-deregistered worker.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58247-h-03-workers-could-withdraw-without-deregister-and-waiting-f_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
