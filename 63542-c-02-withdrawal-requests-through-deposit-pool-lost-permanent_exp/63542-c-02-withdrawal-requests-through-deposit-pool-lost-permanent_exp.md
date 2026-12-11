# Elytra: A user's elyAsset is burned on requestWithdrawal

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63542-c-02-withdrawal-requests-through-deposit-pool-lost-permanent.md -->

## Root cause

A user's elyAsset is burned on requestWithdrawal, but the vault records the deposit pool (msg.sender) as the request owner, so the user's completeWithdrawal() reverts forever and 6e18 underlying HYPE is permanently locked in the vault.

```solidity

        // ─── VERBATIM vulnerable assignment from the finding ───
        withdrawalRequests[requestId] = WithdrawalRequest({
            user: msg.sender, // @> records the CALLER (deposit pool), not the real user -> user can never complete
            asset: asset,
            elyAssetAmount: elyAssetAmount,
```

## Why it's exploitable here

A user's elyAsset is burned on requestWithdrawal, but the vault records the deposit pool (msg.sender) as the request owner, so the user's completeWithdrawal() reverts forever and 6e18 underlying HYPE is permanently locked in the vault.

## Attack path

```mermaid
flowchart TD
  S0["Deposit pool requests withdrawal"]
  S1["Compute underlying owed"]
  S2["Records msg.sender as owner"]
  S3["Stamp request time"]
  S4["User calls completeWithdrawal"]
  H["A user's elyAsset is burned on requestWithdrawal, but the vault record"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L152** — Deposit pool requests withdrawal: Entry: the deposit pool calls `requestWithdrawal` on the user's behalf, forwarding the elyAsset amount to burn.
2. **L157** — Compute underlying owed: Setup: `assetAmount` records the underlying HYPE the burned elyAsset entitles the withdrawer to.
3. **L163** — Records msg.sender as owner: Root cause: stores `user: msg.sender` — the deposit pool, not the real user — as the request owner, orphaning the withdrawal.
4. **L167** — Stamp request time: Setup: records `block.timestamp` on the withdrawal request struct.
5. **L173** — User calls completeWithdrawal: The real user later calls `completeWithdrawal` to redeem the underlying for their already-burned shares.
6. **L175** — Owner check reverts for user: `require(msg.sender == request.user)` fails: the stored owner is the pool, so the user can never complete and the HYPE locks.
7. **L187** — Deposit pool contract: Setup: `ElytraDepositPoolV1` is the intermediary whose address wrongly became the request owner.

## Fix

**Record the real user as the owner of withdrawal requests made through the deposit pool.** The
unstaking vault gains `requestWithdrawalForUser(user, asset, elyAssetAmount)`; it and the existing
`requestWithdrawal` share one internal body that takes the owner as a parameter (`requestWithdrawal`
passes `msg.sender`, as before). `ElytraDepositPoolV1.requestWithdrawal` now calls
`requestWithdrawalForUser` with its own `msg.sender`, the user whose elyAsset it pulled. The storage
layout, `completeWithdrawal` and the existing function signatures are unchanged.

```diff
     function requestWithdrawal(address asset, uint256 elyAssetAmount) external returns (uint256 requestId) {
+        requestId = _requestWithdrawal(msg.sender, asset, elyAssetAmount);
+    }
+
+    // FIX: the deposit pool calls this and names the real user as the request owner.
+    function requestWithdrawalForUser(
+        address user,
+        address asset,
+        uint256 elyAssetAmount
+    ) external returns (uint256 requestId) {
+        requestId = _requestWithdrawal(user, asset, elyAssetAmount);
+    }
+
+    function _requestWithdrawal(
+        address user,
+        address asset,
+        uint256 elyAssetAmount
+    ) internal returns (uint256 requestId) {
         // Pull the pool-approved elyAsset and burn it (the user's receipt token is consumed).
         elyAsset.transferFrom(msg.sender, address(this), elyAssetAmount);
         MockERC20(address(elyAsset)).burn(address(this), elyAssetAmount);
@@
         withdrawalRequests[requestId] = WithdrawalRequest({
-            user: msg.sender, // @> records the CALLER (deposit pool), not the real user -> user can never complete
+            user: user, // FIX: records the user named by the caller (the real user when the pool forwards)
             asset: asset,
@@
         // Request withdrawal through unstaking vault
-        // @> forwards with msg.sender = this pool, so the vault records the POOL as owner, not the user
-        requestId = IElytraUnstakingVault(unstakingVault).requestWithdrawal(asset, elyAssetAmount);
+        // FIX: name the real user (msg.sender here) as the request owner, not this pool
+        requestId = IElytraUnstakingVault(unstakingVault).requestWithdrawalForUser(msg.sender, asset, elyAssetAmount);
```

(`IElytraUnstakingVault` also gains the `requestWithdrawalForUser` declaration.)

**Why it stops the exploit.** The harm is the orphaned request: the pool burns the user's 6e18
elyAsset, the vault stores the pool as the owner, and the user's `completeWithdrawal` reverts with
`not request owner`, leaving 6e18 HYPE locked in the vault. With the fix the request is stored with
the user as owner, so the same `completeWithdrawal` passes the owner check and pays the user the
6e18 HYPE; the vault ends with 0. The run's own check that the pool owns the request
(`require(recordedUser == address(pool))`) then reverts with `request not owned by pool`, the run is
rolled back and no LOCKED-HYPE is marked.

**Provenance.** Pashov Audit Group's recommendation for C-02 in the
[Elytra security review](https://github.com/pashov/audits/blob/master/team/md/Elytra-security-review_2025-07-10.md):
a separate `requestWithdrawalForUser()` in the unstaking vault that takes the user and records it as
the request owner. The finding is marked Resolved, with fixes reviewed at commit `0722d6f` of
`ElytraProtocol/contracts`, but that repository is not public, so the shipped code could not be
compared. One deviation: the recommendation also makes `requestWithdrawalForUser()` callable only by
the deposit pool. This reproduction's vault has no config or deposit-pool reference to check, and the
PoC's run registers none, so the patch leaves the restriction out. The restriction is not what
removes the bug: the vault always pulls and burns the caller's own elyAsset, so a third party calling
`requestWithdrawalForUser` can only pay for another user's withdrawal. In the real protocol the
function should still be gated to the deposit pool, as recommended.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63542-c-02-withdrawal-requests-through-deposit-pool-lost-permanent.sol](patch/src/test/63542-c-02-withdrawal-requests-through-deposit-pool-lost-permanent.sol);
[test/63542-c-02-withdrawal-requests-through-deposit-pool-lost-permanent_patch.sol](test/63542-c-02-withdrawal-requests-through-deposit-pool-lost-permanent_patch.sol)
runs the same `Exploit` against it.

```bash
cd 63542-c-02-withdrawal-requests-through-deposit-pool-lost-permanent_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_requestOwnedByPool_userWithdrawalLockedForever` (control, original code) | PASS: request owned by the pool, user's `completeWithdrawal` reverts, 6e18 HYPE locked in the vault, 6e18 LOCKED-HYPE marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `request not owned by pool`; 0 LOCKED-HYPE marked |
| `test_patched_userCompletesWithdrawalThroughPool` (functionality) | PASS: request through the pool is owned by the user, elyAsset burned, user completes and receives 6e18 HYPE, vault ends at 0, a second completion reverts with `already completed` |
| `test_patched_ownerCheckAndDirectRequestStillWork` (functionality) | PASS: the pool and a third party cannot complete the user's request (`not request owner`); a direct `requestWithdrawal` on the vault is still owned by its caller; both requests pay 6e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault and pool. "Go to the fix" stops on the request record, whose owner
is now the user.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63542-c-02-withdrawal-requests-through-deposit-pool-lost-permanent_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A user's elyAsset is burned on requestWithdrawal, but the vault records the deposit pool (msg.sender) as the request owner, so the user's co**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
