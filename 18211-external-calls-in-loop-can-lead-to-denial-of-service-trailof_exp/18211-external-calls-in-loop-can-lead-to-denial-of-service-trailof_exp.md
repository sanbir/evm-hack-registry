# Unbounded external loops can permanently DoS administration — gas-limit denial of service

> **Vulnerability classes:** vuln/dos/unbounded-loop · vuln/dependency/unsafe-external-call
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18211-external-calls-in-loop-can-lead-to-denial-of-service-trailof.md -->
<!-- date: 2021-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Asset approval/liquidation administration becomes uncallable |
| **Vulnerable contract** | `AaveStrategy.safeApproveAllTokens` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `FailingAsset` via `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2021-01 |
| **Compiler** | `solc 0.8.24` (synthetic) |
| **Bug class** | Unbounded loop over external token calls |

## TL;DR

An ever-growing `assetsMapped` array is traversed with external approvals. One paused/reverting token traps the whole operation; in production, array growth alone can exceed the gas limit.

## Background

The Origin Dollar review identifies this pattern in AaveStrategy and several other contracts. The reduction models the first failing asset and captures the resulting denial of service.

## The vulnerable code

```solidity
for (uint256 i; i < assetsMapped.length; ++i) {
    IApprover(assetsMapped[i]).approve(address(this), type(uint256).max);
}
```

## Root cause

There is no bounded iteration, removal path, or per-item failure handling for an externally controlled, unbounded list.

## Preconditions

- The mapped asset list can grow over time.
- At least one asset can revert or the loop can exceed the block gas limit.

## Attack walkthrough

1. `Exploit` adds a healthy and a paused `FailingAsset`.
2. `safeApproveAllTokens` reaches the paused token and reverts.
3. The `Proof` event at [output.txt:385](output.txt) records the failed administrative call.

## Diagrams

```mermaid
flowchart TD
    A[Growing assetsMapped] --> B[Unbounded approval loop]
    B --> C{External token reverts}
    C --> D[Entire admin operation fails]
```

## Remediation

Process bounded slices, permit removal/compaction, and isolate per-asset failures. Avoid requiring one transaction to call every external token.

## Fix

**Skip a reverting asset in the approval loop and let the governor remove assets.**
`safeApproveAllTokens` wraps each asset's `approve` in `try`/`catch` and emits `ApprovalFailed`
for an asset that reverts, instead of reverting the whole call. A new `removeAsset(uint256)`,
callable only by the governor (the deployer), swap-and-pops an entry so `assetsMapped` no longer
only grows. Existing functions keep their signatures and the storage layout is unchanged
(`governor` is an immutable).

```diff
     function safeApproveAllTokens() external {
-        // @> Unbounded external calls make this administrative operation uncallable.
+        // FIX: a reverting asset is skipped and reported instead of reverting the whole loop.
         for (uint256 i; i < assetsMapped.length; ++i) {
-            IApprover(assetsMapped[i]).approve(address(this), type(uint256).max);
+            try IApprover(assetsMapped[i]).approve(address(this), type(uint256).max) {} catch { emit ApprovalFailed(assetsMapped[i]); }
         }
     }
+    event ApprovalFailed(address indexed asset);
+    event AssetRemoved(address indexed asset);
+    address public immutable governor = msg.sender;
+    // FIX: governance can remove an asset (Origin's removePToken), so the list no longer only grows.
+    function removeAsset(uint256 index) external {
+        require(msg.sender == governor, "Caller is not the Governor");
+        require(index < assetsMapped.length, "Invalid index");
+        address asset = assetsMapped[index];
+        if (index < assetsMapped.length - 1) {
+            assetsMapped[index] = assetsMapped[assetsMapped.length - 1];
+        }
+        assetsMapped.pop();
+        emit AssetRemoved(asset);
+    }
 }
```

**Why it stops the exploit.** The run adds a healthy and a paused asset and requires
`safeApproveAllTokens` to revert. With the fix the healthy asset is approved, the paused asset's
`"paused asset"` revert is caught and reported with `ApprovalFailed`, and the call returns
`ok = true`. `Proof` records `reverted = false` and `require(!ok)` reverts with
`unbounded loop remained callable`, so the run is rolled back. If the list grows too long for one
transaction, the governor can now drop entries with `removeAsset`.

**Provenance.** Trail of Bits (TOB-OUSD-020) recommended allowing iteration over part of the loop
or removing elements. The report's fix log (Appendix E) marks the finding fixed in
[Origin PR #388](https://github.com/OriginProtocol/origin-dollar/pull/388), which added
`InitializableAbstractStrategy.removePToken(uint256)`: governor-only, swap-and-pop, with a
`PTokenRemoved` event. `removeAsset` is that function. The reduction has no governance contract,
so the governor is the deployer, and `addAsset` stays as open as in the PoC. `removePToken` on its
own does not change this run: the call still reverts on the paused asset until governance removes
it in a later transaction. The patch therefore also isolates per-asset failures, as the
Remediation above suggests. That `try`/`catch` is our addition, not Origin's code.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/18211-external-calls-in-loop-can-lead-to-denial-of-service-trailof.sol](patch/src/test/18211-external-calls-in-loop-can-lead-to-denial-of-service-trailof.sol);
[test/18211-external-calls-in-loop-can-lead-to-denial-of-service-trailof_patch.sol](test/18211-external-calls-in-loop-can-lead-to-denial-of-service-trailof_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `safeApproveAllTokens` reverts with `paused asset`, `Proof(reverted: true, 2)` |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `unbounded loop remained callable`; with the same two assets `safeApproveAllTokens` succeeds and emits `ApprovalFailed` for the paused one |
| `test_patched_approvesEveryWorkingAsset` (functionality) | PASS: the assets before and after a paused one both get a max allowance, and only the paused one is reported |
| `test_patched_governorCanRemoveAssets` (functionality) | PASS: a non-governor and an out-of-range index are rejected; swap-and-pop keeps the other entries; the loop then reports nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed strategy. "Go to the fix" stops on the `safeApproveAllTokens` call,
which now returns `ok = true`. The Playground has no source view for the `AaveStrategy` the
exploit creates, so its changed lines (21 and 28-37) are not stepped through; they are shown
with `+` marks higher up in the same source pane, not on the line "Go to the fix" selects.

## How to reproduce

```bash
cd evm-hack-registry/18211-external-calls-in-loop-can-lead-to-denial-of-service-trailof_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/18211-external-calls-in-loop-can-lead-to-denial-of-service-trailof.md)
- [Trail of Bits Origin Dollar review](https://github.com/trailofbits/publications/blob/master/reviews/OriginDollar.pdf)
- [Synthetic test](test/18211-external-calls-in-loop-can-lead-to-denial-of-service-trailof.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/OriginDollar.pdf*
