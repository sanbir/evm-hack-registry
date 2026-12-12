# Accountable: An async-pending cancel leaves its redeem request queued with shares intact while pendingC

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62970-critical-dos-in-queue-processing-if-async-cancellations-are.md -->

## Root cause

An async-pending cancel leaves its redeem request queued with shares intact while pendingCancelRedeemRequest=true, so processUpToShares() permanently reverts on the _fulfillRedeemRequest cancel guard and every queued share (150 shares here: A's 50 stuck at the head + B's 100 behind it) is frozen and unclaimable.

```solidity
        if (state.pendingRedeemRequest == 0) revert NoPendingRedeemRequest();
        if (state.pendingCancelRedeemRequest) revert CancelRedeemRequestPending();

        state.pendingCancelRedeemRequest = true;

        bool canCancel = strategy.onCancelRedeemRequest(address(this), controller); // @> async strategy returns false: flag set true but the queued shares are left UN-REDUCED
```

## Why it's exploitable here

An async-pending cancel leaves its redeem request queued with shares intact while pendingCancelRedeemRequest=true, so processUpToShares() permanently reverts on the _fulfillRedeemRequest cancel guard and every queued share (150 shares here: A's 50 stuck at the head + B's 100 behind it) is frozen and unclaimable.

## Attack path

```mermaid
flowchart TD
  S0["Per-controller vault state map"]
  S1["Read pending-cancel flag"]
  S2["Cancel a queued redeem"]
  S3["Flag set, request left queued"]
  S4["Fulfill reverts on cancel guard"]
  H["An async-pending cancel leaves its redeem request queued with shares i"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L105** — Per-controller vault state map: Setup: maps each controller to its `VaultState` holding redeem and cancel flags.
2. **L127** — Read pending-cancel flag: Returns whether a controller has an async cancel pending — the flag that later blocks queue processing.
3. **L146** — Cancel a queued redeem: `cancelRedeemRequest` marks a controller's queued redeem for async cancellation.
4. **L152** — Flag set, request left queued: Root cause: sets `pendingCancelRedeemRequest=true` but leaves the request in the FIFO with shares intact, so processing later trips its own cancel guard.
5. **L167** — Fulfill reverts on cancel guard: `_fulfillRedeemRequest` reverts when it hits a request flagged pending-cancel — the guard that permanently jams `processUpToShares`.
6. **L191** — Read next queued request: `_processRequest` pulls the head request's controller, shares, and price as the queue is walked.
7. **L228** — Vault-state struct definition: Setup: declares the `VaultState` struct, including the pending-cancel flag.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62970-critical-dos-in-queue-processing-if-async-cancellations-are_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **An async-pending cancel leaves its redeem request queued with shares intact while pendingCancelRedeemRequest=true, so processUpToShares() pe**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Drop async cancellation: a redeem cancel completes at once or reverts.** `cancelRedeemRequest()`
no longer sets `pendingCancelRedeemRequest` before asking the strategy. If the strategy will not
cancel now, the call reverts with a new `CancelRedeemRequestFailed()` error; otherwise the request
leaves the queue and its shares are reduced in the same call. The new error takes the place of a
blank line, so the state layout, the external interface and every other function are unchanged.
This is the behaviour Accountable shipped (commit `2eeb273`, verified by Cyfrin; the verified,
deployed AccountableAsyncRedeemVault on Ethereum, `0x05ed3da1deeaaa57c8e09986e95ac271572dcf89`,
has the same `if (!canCancel) revert CancelRedeemRequestFailed();`).

```diff
     error RedeemRequestWasCancelled();
-
+    error CancelRedeemRequestFailed(); // FIX: the strategy refused an instant cancel
     event CancelRedeemRequest(address indexed controller, uint256 requestId, address indexed caller);
 
@@
         if (state.pendingRedeemRequest == 0) revert NoPendingRedeemRequest();
         if (state.pendingCancelRedeemRequest) revert CancelRedeemRequestPending();
 
-        state.pendingCancelRedeemRequest = true;
-
-        bool canCancel = strategy.onCancelRedeemRequest(address(this), controller); // @> async strategy returns false: flag set true but the queued shares are left UN-REDUCED
-        if (canCancel) {
-            uint256 pendingShares = state.pendingRedeemRequest;
+        bool canCancel = strategy.onCancelRedeemRequest(address(this), controller);
+        if (!canCancel) revert CancelRedeemRequestFailed(); // FIX: no async cancels; the flag is never left set with shares queued
 
-            _fulfillCancelRedeemRequest(uint128(requestId), controller);
-            _reduce(controller, pendingShares);
-        }
+        uint256 pendingShares = state.pendingRedeemRequest;
+
+        _fulfillCancelRedeemRequest(uint128(requestId), controller);
+        _reduce(controller, pendingShares);
         emit CancelRedeemRequest(controller, requestId, msg.sender);
     }
```

**Why it stops the exploit.** The DoS needs a request that is still in the queue with its shares
while `pendingCancelRedeemRequest` is true, so that `_fulfillRedeemRequest()` reverts with
`RedeemRequestWasCancelled()` every time `processUpToShares()` reaches it. With the fix that state
cannot arise: the async strategy's `false` makes A's cancel revert with `CancelRedeemRequestFailed()`
and no flag is set, and a strategy that returns `true` takes the request out of the queue at once.
In the Playground the `Exploit`'s `run()` reverts at A's cancel, so nothing is recorded as frozen
(0 instead of 150 LOCKED-SHARES at the harm probe). Run step by step, the same queue then processes
normally: A's 50 and B's 100 shares are both served and the head reaches the tail.

**Provenance.** Cyfrin recommended removing async cancellation support; Accountable fixed it in
commit `2eeb273` of its private `credit-vaults-internal` repository, and Cyfrin confirmed "Async
cancelation of redeem requests now removed". The commit is not public, so the patch follows the
`cancelRedeemRequest()` of that deployed AccountableAsyncRedeemVault. Only
that change is adopted: the deployed contract's other later changes (a `receiver` argument, the
share transfer back, the request-id lookup, dropping the flag field and its
`CancelRedeemRequestPending` check) are left out. The now-unreachable `CancelRedeemRequestPending`
check stays, and the PoC's own `AccountableAsyncRedeemVaultFixed` control contract is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62970-critical-dos-in-queue-processing-if-async-cancellations-are.sol](patch/src/test/62970-critical-dos-in-queue-processing-if-async-cancellations-are.sol);
[test/62970-critical-dos-in-queue-processing-if-async-cancellations-are_patch.sol](test/62970-critical-dos-in-queue-processing-if-async-cancellations-are_patch.sol)
runs the same `Exploit` against it.

```bash
cd 62970-critical-dos-in-queue-processing-if-async-cancellations-are_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_asyncCancelBricksQueue` (control, original code) | PASS: `processUpToShares()` reverts, head stuck at request 1, 150 shares (A 50 + B 100) frozen |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `CancelRedeemRequestFailed()`, 0 frozen shares; step by step, no flag is left and both A's 50 and B's 100 shares are processed |
| `test_patched_syncCancelStillWorks` (functionality) | PASS: with a strategy that cancels at once, A's request leaves the queue with its shares reduced and B is processed |
| `test_patched_queueProcessingUnchanged` (functionality) | PASS: a pass capped at 50 shares serves A only, a second pass serves B and drains the queue |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the `CancelRedeemRequestFailed()`
revert in `cancelRedeemRequest()`.
