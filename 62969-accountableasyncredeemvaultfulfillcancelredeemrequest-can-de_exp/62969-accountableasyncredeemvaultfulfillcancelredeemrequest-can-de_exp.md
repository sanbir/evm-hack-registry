# Accountable: fulfillCancelRedeemRequest calls _reduce with the pendingRedeemRequest that _fulfillCancel

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62969-accountableasyncredeemvaultfulfillcancelredeemrequest-can-de.md -->

## Root cause

fulfillCancelRedeemRequest calls _reduce with the pendingRedeemRequest that _fulfillCancelRedeemRequest already zeroed, so _reduce(controller,0) no-ops and leaves a stale 100-share request in the FIFO queue (totalQueuedShares desynced); processUpToShares then hits it and _fulfillRedeemRequest reverts NoRedeemRequest permanently, freezing all subsequent queue redemptions (100 shares locked, recorde

```solidity

    function fulfillCancelRedeemRequest(address controller) public override onlyOperatorOrStrategy {
        _fulfillCancelRedeemRequest(_requestIds[controller], controller);
        _reduce(controller, _vaultStates[controller].pendingRedeemRequest); // @> pendingRedeemRequest already zeroed -> _reduce(controller,0) no-ops, request left stale in queue
    }
}
```

## Why it's exploitable here

fulfillCancelRedeemRequest calls _reduce with the pendingRedeemRequest that _fulfillCancelRedeemRequest already zeroed, so _reduce(controller,0) no-ops and leaves a stale 100-share request in the FIFO queue (totalQueuedShares desynced); processUpToShares then hits it and _fulfillRedeemRequest reverts NoRedeemRequest permanently, freezing all subsequent queue redemptions (100 shares locked, recorded to SINK).

## Attack path

```mermaid
flowchart TD
  S0["Token decimals constant"]
  S1["Queue a redeem request"]
  S2["Compute request share price"]
  S3["Reduce leftover queued shares"]
  S4["Init processed-shares counter"]
  H["fulfillCancelRedeemRequest calls _reduce with the pendingRedeemRequest"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L39** — Token decimals constant: Setup: declares the vault share token's 18 decimals.
2. **L114** — Queue a redeem request: `requestRedeem` pushes a controller's share-redeem request into the FIFO queue that processing later walks.
3. **L129** — Compute request share price: Locks in the request's `sharePrice` from its total value and shares at request time.
4. **L161** — Reduce leftover queued shares: Inside `_reduce`, subtracts the passed amount from `currentShares` to get the remainder left queued.
5. **L197** — Init processed-shares counter: `processUpToShares` starts counting how many queued shares it clears this call.
6. **L220** — View pending redeem amount: Read-only helper returning a controller's outstanding pending-redeem shares.
7. **L238** — Reduce reads already-zeroed value: Root cause: passes a `pendingRedeemRequest` already zeroed by the cancel handler, so `_reduce(controller,0)` no-ops and a stale 100-share entry jams the queue.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62969-accountableasyncredeemvaultfulfillcancelredeemrequest-can-de_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **fulfillCancelRedeemRequest calls _reduce with the pendingRedeemRequest that _fulfillCancelRedeemRequest already zeroed, so _reduce(controlle**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Cache the pending shares before the cancel zeroes them, and reduce the queue by that amount.**
`fulfillCancelRedeemRequest()` reads `pendingRedeemRequest` into `pendingShares` before
`_fulfillCancelRedeemRequest()` sets it to 0, and passes `pendingShares` to `_reduce()`. Only
this function changes: no new state, and the storage layout and interface are the same. This is
the fix Accountable shipped (commit `84946dd`, verified by Cyfrin).

```diff
     function fulfillCancelRedeemRequest(address controller) public override onlyOperatorOrStrategy {
+        uint256 pendingShares = _vaultStates[controller].pendingRedeemRequest; // FIX: cache before _fulfillCancelRedeemRequest zeroes it
         _fulfillCancelRedeemRequest(_requestIds[controller], controller);
-        _reduce(controller, _vaultStates[controller].pendingRedeemRequest); // @> pendingRedeemRequest already zeroed -> _reduce(controller,0) no-ops, request left stale in queue
+        _reduce(controller, pendingShares); // FIX: reduce by the cached shares -> request deleted, totalQueuedShares synced
     }
```

**Why it stops the exploit.** The DoS needs the cancelled request to stay in the queue with its
100e18 shares while `pendingRedeemRequest` is 0. With the fix, `_reduce` receives the cached
100e18, so it deletes the request and `totalQueuedShares` drops from 100e18 to 0. There is no
stale entry for `processUpToShares()` to revert on. The PoC's run requires the stale request, so
it reverts with `request should remain stale in queue`, and no `LOCKED-shares` are marked at the
sink. Queue processing still works: a request queued after the cancel is fulfilled.

**Provenance.** Cyfrin's Accountable v2.0 report
([finding](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-10-16-cyfrin-accountable-v2.0.md))
records "Fixed in commit 84946dd" for this issue, and Cyfrin verified that `pendingShares` is
now cached before the fulfill and passed to `_reduce`. The commit is in a private repository
(`credit-vaults-internal`), so the patch is built from that description. Cyfrin's sample reads
`state.pendingRedeemRequest`, but `state` is not declared in this function; the patch reads
`_vaultStates[controller].pendingRedeemRequest`. The PoC file's own `AccountableAsyncRedeemVaultFixed`
already models the same change and is left as it is.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62969-accountableasyncredeemvaultfulfillcancelredeemrequest-can-de.sol](patch/src/test/62969-accountableasyncredeemvaultfulfillcancelredeemrequest-can-de.sol);
[test/62969-accountableasyncredeemvaultfulfillcancelredeemrequest-can-de_patch.sol](test/62969-accountableasyncredeemvaultfulfillcancelredeemrequest-can-de_patch.sol)
runs the same `Exploit` against it and replays its steps.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fulfillCancelDesyncsQueue_permanentDoS` (control, original code) | PASS: request keeps 100e18 shares, `pendingRedeemRequest` 0, `totalQueuedShares` 100e18; `processUpToShares` reverts twice; 100e18 `LOCKED-shares` at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `request should remain stale in queue`; replayed steps delete the request, `totalQueuedShares` is 0, processing succeeds and a later 50e18 request is fulfilled |
| `test_patched_cancelThenProcessServesNextRedeemer` (functionality) | PASS: with 100e18 and 50e18 queued, only the operator can finalise the cancel; it removes the 100e18 request, leaves the other untouched, and processing fulfills the 50e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the line that caches the pending
shares in `fulfillCancelRedeemRequest`.
