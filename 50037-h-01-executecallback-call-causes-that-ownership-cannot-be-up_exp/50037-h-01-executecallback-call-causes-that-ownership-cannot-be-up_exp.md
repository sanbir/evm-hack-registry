# NFTMirror: `executeCallback` on the native NFT rolls back the ownership update, so the old owner still pulls 1000

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/dependency/unsafe-external-call

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/50037-h-01-executecallback-call-causes-that-ownership-cannot-be-up.md -->
<!-- date: 2024-12 -->

## Key info

| | |
|---|---|
| **Protocol** | NFTMirror |
| **Finding** | Pashov H-01, AuditVault 50037 |
| **Vulnerable code** | `Beacon.triggerOwnershipUpdate` |
| **Harm** | The native-chain callback reverts, so the new owner is not stored. The old owner still pulls 1000. The control skips the callback, stores the new owner, and that owner receives 1000 |
| **Chain** | local synthetic |

## TL;DR

`triggerOwnershipUpdate` sets the new owner and then calls `executeCallback` on `shadowAddress`. On the NFT's native chain that address is the NFT itself, and the NFT's `executeCallback` reverts. The owner write rolls back. The old owner is unchanged and pulls 1000. The control beacon does not call the callback. The new owner is stored, the old owner's pull reverts, and the new owner receives 1000.

## The vulnerable code

```solidity
function triggerOwnershipUpdate(address shadowAddress, address newOwner, bytes32 guid) external {
    NFT(shadowAddress).setOwner(newOwner);
    INFTShadow _shadow = INFTShadow(shadowAddress);
    // @> VULN: on the native chain shadowAddress is the NFT, so executeCallback reverts and the owner write rolls back
    _shadow.executeCallback(guid);
}
```

The report's fix is to call `executeCallback` only when the update is not running on the NFT's native chain.

## Root cause

`_updateOwnership` always ends in `_shadow.executeCallback(guid)`. The decoded `shadowAddress` is the NFT contract when the message is applied on the native chain. That contract has no successful callback, so the whole update reverts and the previous owner remains.

## Preconditions

The NFT holds 1000 and its owner is the old owner. The beacon calls `executeCallback` on that same NFT. The control beacon only calls `setOwner`. `run()` does not warp.

## Attack walkthrough

1. Mint 1000 to the native NFT and 1000 to the control NFT.
2. `triggerOwnershipUpdate` sets the new owner and calls `executeCallback`. The NFT reverts with `no callback on native nft`.
3. The owner is still the old owner. That owner pulls 1000.
4. The control update stores the new owner and does not call the callback.
5. The old owner's pull reverts. The new owner pulls 1000.

## Diagrams

```mermaid
flowchart TD
    A["Native NFT holds 1000 and the old owner"] --> B["triggerOwnershipUpdate writes the new owner"]
    B --> C["VULN: executeCallback is called on the NFT itself"]
    C --> D["NFT reverts and the owner write rolls back"]
    D --> E["Old owner pulls 1000"]
    E --> F["Control skips the callback and stores the new owner"]
    F --> G["Old owner pull reverts and the new owner receives 1000"]
```

## Impact

The ownership update that should have removed the old owner does not stick. The old owner moves 1000. On the control path the update completes and the new owner receives 1000.

## Fix

**Call executeCallback only when the collection is not native to this chain.** `triggerOwnershipUpdate`
now works out `isNative` (the current chain is the collection's base chain) and calls
`_shadow.executeCallback(guid)` only when it is false. The owner write, the storage layout and the
external interface are unchanged; the only addition is the file-level constant that names the
collection's native chain.

```diff
-
+uint256 constant BASE_COLLECTION_CHAIN_ID = 1; // FIX: the collection's native chain (the NFT lives on Ethereum)
 contract Beacon {
     function triggerOwnershipUpdate(address shadowAddress, address newOwner, bytes32 guid) external {
         NFT(shadowAddress).setOwner(newOwner);
         INFTShadow _shadow = INFTShadow(shadowAddress);
-        // @> VULN: on the native chain shadowAddress is the NFT, so executeCallback reverts and the owner write rolls back
-        _shadow.executeCallback(guid);
+        bool isNative = block.chainid == BASE_COLLECTION_CHAIN_ID; // FIX: on the native chain shadowAddress is the NFT itself
+        if (!isNative) _shadow.executeCallback(guid); // FIX: only an NFTShadow on a remote chain gets the callback
     }
 }
```

**Why it stops the exploit.** The harm needs the native-chain update to roll back, so the old owner
keeps `owner` and pulls the 1000. With the fix the run is on chain 1, the collection's native chain,
so `isNative` is true, the NFT's reverting `executeCallback` is never called and the `setOwner` write
stays. `run()` requires the update to have been blocked; it was not, so it reverts with
`native update did not revert` and the old owner pulls nothing. Replaying the same update on the
same state stores the new owner, the old owner's `pull` reverts with `owner`, and the new owner
pulls the 1000. On a remote chain, where the target is an NFTShadow, the callback still runs.

**Provenance.** Pashov H-01 recommends `if (!isNative) _shadow.executeCallback(guid);`. Guardian's
review of Yuga Labs' NFT Shadows reports the same bug (H-01, `Beacon.sol:595`) with the same
recommendation and records it as resolved in commit `cc3f87a`; the Pashov report lists a
fixes-review commit `4929802`. The `yuga-labs/NFTMIrror` repository is not public, so the shipped
code could not be read and the patch applies the recommendation. In the real `Beacon`, `isNative`
comes from the collection's registered base chain id; this synthetic `Beacon` has no collection
config, so the native chain is a constant (1, Ethereum, the chain the Playground runs on).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/50037-h-01-executecallback-call-causes-that-ownership-cannot-be-up.sol](patch/src/test/50037-h-01-executecallback-call-causes-that-ownership-cannot-be-up.sol);
[test/50037-h-01-executecallback-call-causes-that-ownership-cannot-be-up_patch.sol](test/50037-h-01-executecallback-call-causes-that-ownership-cannot-be-up_patch.sol)
runs the same `Exploit` against it on chain id 1.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_oldOwnerStillMovesTheBalance` (control, original code) | PASS: native update rolled back, old owner pulls 1000; control beacon pays the new owner 1000 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `native update did not revert`; old owner gets 0; replayed update stores the new owner, old owner's pull reverts, new owner pulls 1000 |
| `test_patched_nativeUpdateMovesOwnership` (functionality) | PASS: honest native update moves ownership, new owner receives 1000, old owner's pull reverts |
| `test_patched_shadowChainStillRunsCallback` (functionality) | PASS: on a remote chain the owner is written and `executeCallback` runs once with the message guid |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Beacon. "Go to the fix" stops on the line that skips `executeCallback`
on the native chain.

## How to reproduce

```bash
cd 50037-h-01-executecallback-call-causes-that-ownership-cannot-be-up_exp
forge test -vv
```

`run()` does not warp. The old owner ends with 1000 from the native NFT. The control NFT's new owner ends with 1000.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/50037-h-01-executecallback-call-causes-that-ownership-cannot-be-up.md
- Pashov NFTMirror review (30 December 2024): https://github.com/pashov/audits/blob/master/team/md/NFTMirror-security-review_2024-12-30.md
