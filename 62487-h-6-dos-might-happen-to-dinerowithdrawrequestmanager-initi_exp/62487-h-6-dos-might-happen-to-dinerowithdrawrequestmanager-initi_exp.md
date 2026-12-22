# Notional Exponent H-6: `uint16 s_batchNonce` overflow permanently bricks Dinero withdrawals

> **Vulnerability classes:** integer-bounds DoS · permanent liveness brick · undersized nonce type
>
> **Reproduction:** a faithful minimal reproduction of `DineroWithdrawRequestManager`
> `_initiateWithdrawImpl` (Sherlock `2025-06-notional-exponent`, `withdraws/Dinero.sol`
> L17-39 @ main). The reverting increment is reproduced **verbatim** (marked `@>`); PirexETH,
> the pxETH token, and the upxETH ERC-1155 receipt are faithful minimal doubles. Local
> deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat.md -->
<!-- date: 2025-06 -->

## Root cause

Every withdrawal packs a unique `requestId` out of three fields — a per-request `nonce` and
the batch range `[initialBatchId, finalBatchId]`:

```solidity
uint256 nonce = ++s_batchNonce;                              // @> s_batchNonce is uint16
// ...
return nonce << 240 | initialBatchId << 120 | finalBatchId;  // nonce gets the top 16 bits
```

The nonce is given only the top **16 bits** of the id, so `s_batchNonce` is declared as a
`uint16`. Under Solidity 0.8 checked arithmetic, once `s_batchNonce` reaches its maximum
`65535`, the pre-increment `++s_batchNonce` **reverts on overflow** — and it runs on *every*
`initiateWithdraw`. There is no branch that skips it and no way to reset it. So the
65,536th withdrawal, and every one after it, reverts.

## Why it's exploitable here

- **The counter only ever goes up, and anyone can turn it.** `s_batchNonce` increments once
  per `initiateWithdraw`, permissionlessly, across all accounts and vaults that route through
  this manager. An attacker calls `stakeTokens` + `initiateWithdraw` in a loop (different
  accounts through an approved vault) to drive it to `65535`.
- **The brick is permanent.** After the cap there is no recovery path: the increment reverts
  before any state can change, so the manager can never issue another withdrawal.
- **Deposited assets are stranded.** `initiateWithdraw` is the *only* exit. Once it reverts
  unconditionally, every depositor's staked pxETH held by the manager is locked forever —
  a protocol-wide liveness failure, not a per-user inconvenience.

## Attack path

```mermaid
flowchart TD
  A["Attacker loops stakeTokens + initiateWithdraw<br/>across accounts (permissionless)"] --> B["s_batchNonce climbs to uint16 max 65535"]
  B --> C["Any depositor calls initiateWithdraw"]
  C --> D["Line 110: PirexETH.initiateRedemption — normal exit"]
  D --> E["Line 114: uint256 nonce = ++s_batchNonce"]
  E --> F["65535 + 1 overflows uint16 → checked-arithmetic REVERT"]
  F --> G["initiateWithdraw reverts forever"]
  G --> H["Every depositor's staked pxETH locked permanently"]
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line:

1. **Line 110** — `PirexETH.initiateRedemption(...)`: a depositor takes the normal exit path;
   the manager redeems their staked pxETH from PirexETH.
2. **Line 111** — `uint256 finalBatchId = PirexETH.batchId()`: execution reaches the nonce
   increment. The very next line, `++s_batchNonce` (line 114), reverts on `uint16` overflow —
   the whole `initiateWithdraw` reverts and the 50 pxETH stays locked.
3. **Line 79** (root cause) — `uint16 internal s_batchNonce`: the undersized type is the bug.
   Widen the nonce's bit budget and the revert disappears.

> The reverting `++` at line 114 jumps into a compiler-generated overflow-panic block that
> carries no source line, so the Playground anchors the "VULN" step on line 111 (the last
> executed line before the revert) and marks the `uint16` declaration on line 79 as the
> root cause.

## PoC

Registry (Foundry, local deploy — exploit path + a wide-nonce control):

```bash
cd 62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initi_exp
forge test -vv
```

Expected: `test_nonceOverflow_bricksWithdrawals` PASS (with `s_batchNonce` pinned at its
`uint16` max `65535`, `initiateWithdraw` reverts on the `++` overflow and 50 pxETH is routed
to the sink as permanently un-withdrawable) and `test_control_wideNonce_withdrawSucceeds` PASS
(the same 65535 starting point with a wide nonce does **not** revert — the withdrawal
succeeds). The browser EVM Playground is served at
`/hacks/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initi/`.

## Remediation

The nonce is a `uint16` only because it is squeezed into the top 16 bits of `requestId`
alongside two `uint120` batch ids. Free up bits for the nonce so it cannot realistically
overflow. Because `PirexETH.batchId()` advances only once per 32-ETH redemption, storing the
full `finalBatchId` is wasteful — store the small `deltaBatchId = finalBatchId - initialBatchId`
instead and give the nonce ~120 bits:

```code
|255------136|135---------16|15---------0|
|s_batchNonce|initialBatchId|deltaBatchId|
```

```solidity
uint120 internal s_batchNonce;                 // was uint16
// ...
uint16 deltaBatchId = uint16(finalBatchId - initialBatchId);
return uint256(s_batchNonce) << 136 | initialBatchId << 16 | deltaBatchId;
```

A `uint120` nonce cannot overflow in any realistic timeframe, so the withdrawal path stays
live. Notional fixed this in
[notional-v4 PR #20](https://github.com/notional-finance/notional-v4/pull/20/files).

## Fix

**Give each withdrawal its own cooldown holder and use its address as the request id.**
`_initiateWithdrawImpl` no longer runs `++s_batchNonce`. It deploys a `DineroCooldownHolder`
that takes the pxETH, calls `PirexETH.initiateRedemption` and keeps the request's
`initialBatchId`/`finalBatchId`, and it returns the holder's address as the request id. The
manager's interface is unchanged, and `s_batchNonce` keeps its slot but is no longer read or
incremented. This is the design Notional shipped in
[notional-v4 PR #20](https://github.com/notional-finance/notional-v4/pull/20/files), reduced to
this PoC's model.

```diff
 contract DineroWithdrawRequestManager {
-    uint16 internal s_batchNonce; // @> too small — overflows at 65535
+    uint16 internal s_batchNonce; // FIX: no longer read or incremented (slot kept)
     uint256 internal constant MAX_BATCH_ID = type(uint120).max;
@@
         internal
         returns (uint256 requestId)
     {
-        uint256 initialBatchId = PirexETH.batchId();
+        // FIX: no ++s_batchNonce. A fresh holder redeems this request and keeps its batch ids;
+        // its address makes the request id unique, so there is no counter left to overflow.
+        DineroCooldownHolder holder = new DineroCooldownHolder(address(this), PirexETH, pxETH);
+        pxETH.approve(address(holder), amountToWithdraw);
+        holder.startCooldown(amountToWithdraw);
+        return uint256(uint160(address(holder)));
+    }
+}
+
+/*//////////////////////////////////////////////////////////////
+   DineroCooldownHolder — FIX: one per withdrawal request. It holds the
+   pxETH being redeemed, the upxETH receipts, and the batch range.
+//////////////////////////////////////////////////////////////*/
+contract DineroCooldownHolder {
+    address public immutable manager;
+    IPirexETH public immutable PirexETH;
+    PxETH public immutable pxETH;
+    uint256 public initialBatchId;
+    uint256 public finalBatchId;
+
+    constructor(address _manager, IPirexETH _pirex, PxETH _px) {
+        manager = _manager;
+        PirexETH = _pirex;
+        pxETH = _px;
+    }
+
+    function startCooldown(uint256 amountToWithdraw) external {
+        require(msg.sender == manager);
+        require(initialBatchId == 0 && finalBatchId == 0);
+        pxETH.transferFrom(manager, address(this), amountToWithdraw);
+
+        initialBatchId = PirexETH.batchId();
         pxETH.approve(address(PirexETH), amountToWithdraw);
         PirexETH.initiateRedemption(amountToWithdraw, address(this), false);
-        uint256 finalBatchId = PirexETH.batchId();
-        // @> BUG: s_batchNonce is uint16; once it is 65535 this ++ reverts on overflow,
-        // @> so initiateWithdraw reverts forever and deposited assets are locked.
-        uint256 nonce = ++s_batchNonce;
-
-        require(initialBatchId < MAX_BATCH_ID);
-        require(finalBatchId < MAX_BATCH_ID);
-        return nonce << 240 | initialBatchId << 120 | finalBatchId;
+        finalBatchId = PirexETH.batchId();
     }
 }
```

**Why it stops the exploit.** The attack needs every `initiateWithdraw` to run the `uint16`
increment, so that once the counter reaches 65535 the call reverts. The patched withdrawal never
touches the counter: uniqueness of the request id comes from the freshly deployed holder's
address. With `s_batchNonce` seeded to 65535 exactly as before, the depositor's withdrawal
returns normally, the 50 pxETH goes to PirexETH for redemption, and 0 pxETH is marked as locked
(the original run locked 50 pxETH).

**Provenance.** The finding recommended widening the nonce to `uint120` and storing a
`deltaBatchId` instead of the full final batch id. The Remediation section above links PR #20 as
that fix, but Notional shipped a different change: PR #20 ("Bugfix/dinero batch ids", merge
commit 5e4786c) removes `s_batchNonce` and moves each redemption into a per-request
`DineroCooldownHolder` clone whose address is the request id. This patch applies that change to
the PoC's reduction of `_initiateWithdrawImpl`, with three deviations: the holder is created with
`new` rather than as an OpenZeppelin `Clones` copy of an implementation deployed in
`_initialize`; the holder pulls the pxETH with `transferFrom` after the manager approves it,
because the PoC's pxETH double has no `transfer()`; and the PR's finalize side
(`_finalizeWithdrawImpl`, `canFinalizeWithdrawRequest` reading the batch ids from the holder) is
not part of this model. `s_batchNonce`, `MAX_BATCH_ID` and the PoC's `_forceBatchNonce` /
`batchNonce` helpers stay so the storage layout and the unchanged `Exploit` still compile.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initi.sol](patch/src/test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initi.sol);
[test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initi_patch.sol](test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initi_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initi_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_nonceOverflow_bricksWithdrawals` (control, original code) | PASS: `s_batchNonce` at 65535, `initiateWithdraw` reverts, 50 pxETH locked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: counter still at 65535, 0 pxETH locked, 50 pxETH in redemption at PirexETH; a second withdrawal also succeeds and the counter is never incremented |
| `test_patched_withdrawRequestsAreUniqueAndRecordBatches` (functionality) | PASS: two withdrawals (50 and 100 pxETH) get distinct ids, each holder records batch 5 as its range, PirexETH receives all 150 pxETH, and a holder cannot be started twice or by anyone but its manager |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops where the holder's `startCooldown`
returns: the step after it on the original code was the reverting `++s_batchNonce`, and the
patched manager instead returns the holder's address as the request id.

## References

- Sherlock 2025-06-notional-exponent, issue #580: https://github.com/sherlock-audit/2025-06-notional-exponent-judging/issues/580
- Vulnerable code: https://github.com/sherlock-audit/2025-06-notional-exponent/blob/main/notional-v4/src/withdraws/Dinero.sol#L17-L39
