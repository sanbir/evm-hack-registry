# Reentrant `mintMultiple` callback — untrusted external call

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/dependency/unsafe-external-call
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18201-reentrancy-and-untrusted-contract-call-in-mintmultiple-diffi.md -->
<!-- date: 2021-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Reentrant asset callback can mutate vault accounting before mint completion |
| **Vulnerable contract** | `VaultCore.mintMultiple` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `CallbackAsset` via `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2021-01 |
| **Compiler** | `solc 0.8.24` (synthetic) |
| **Bug class** | Reentrancy through arbitrary `transferFrom` |

## TL;DR

`mintMultiple` computes state and then calls every caller-supplied asset. A malicious token's `transferFrom` callback re-enters `mint`, proving that the no-guard ordering exposes temporary accounting state.

## Background

The Origin Dollar finding notes that unsupported assets are skipped in pricing but still called in the transfer loop. The reduction isolates that callback boundary and the missing `nonReentrant` guard.

## The vulnerable code

```solidity
for (uint256 i; i < assets.length; ++i) {
    ICallbackAsset(assets[i]).transferFrom(msg.sender, address(this), amounts[i]);
}
```

## Root cause

The vault trusts an arbitrary token contract before settling the temporary imbalance and mint state. No reentrancy guard protects the externally callable minting family.

## Preconditions

- The caller can supply an asset address.
- The supplied asset implements a callback-capable `transferFrom`.

## Attack walkthrough

1. `Exploit` passes `CallbackAsset` to `mintMultiple`.
2. `CallbackAsset.transferFrom` calls `VaultCore.mint` while the outer call is active.
3. The `Proof` event at [output.txt:380](output.txt) shows `rebaseCount = 1` from the callback.

## Diagrams

```mermaid
sequenceDiagram
    participant E as Exploit
    participant V as VaultCore
    participant T as Malicious asset
    E->>V: mintMultiple(assets)
    V->>T: transferFrom()
    T->>V: mint() re-entry
    V-->>E: outer call continues with corrupted ordering
```

## Remediation

Validate asset membership and non-zero amounts before any transfer, add `nonReentrant` to `mint`, `mintMultiple`, and redemption functions, and avoid arbitrary callbacks where possible.

## Fix

**Guard mintMultiple and mint with a reentrancy lock.** `mintMultiple()` and `mint()` get
Origin's `nonReentrant` modifier, copied from the fix Origin shipped for this finding
([origin-dollar commit c9e3adc](https://github.com/OriginProtocol/origin-dollar/commit/c9e3adc7a4f3bd1d8c2cf58135ee7c81479761fa),
PR #380 "Reentrancy fix (TOB-OUSD-10)"). The lock status lives in the fixed slot
`keccak256("OUSD.reentry.status")`, so no state variable is added and the storage layout and
the external interface are unchanged.

```diff
-    function mintMultiple(address[] calldata assets, uint256[] calldata amounts) external {
+    function mintMultiple(address[] calldata assets, uint256[] calldata amounts) external nonReentrant {
         require(assets.length == amounts.length, "length");
 ...
-    function mint(uint256 amount) external {
-        // @> Missing reentrancy guard lets an untrusted transferFrom callback re-enter.
+    function mint(uint256 amount) external nonReentrant {
+        // FIX: nonReentrant - a transferFrom callback can no longer re-enter the vault.
         rebaseCount += 1;
         temporaryImbalance += amount;
     }
+
+    // FIX: Origin's reentrancy guard (TOB-OUSD-10). The status lives in a fixed slot,
+    // keccak256("OUSD.reentry.status"), so the storage layout does not change.
+    bytes32 private constant reentryStatusPosition = 0x53bf423e48ed90e97d02ab0ebab13b2a235a6bfbe9c321847d5c175333ac4535;
+    uint256 constant _NOT_ENTERED = 1;
+    uint256 constant _ENTERED = 2;
+
+    modifier nonReentrant() {
+        bytes32 position = reentryStatusPosition;
+        uint256 _reentry_status;
+        assembly {
+            _reentry_status := sload(position)
+        }
+        require(_reentry_status != _ENTERED, "Reentrant call");
+        assembly {
+            sstore(position, _ENTERED)
+        }
+        _;
+        assembly {
+            sstore(position, _NOT_ENTERED)
+        }
+    }
 }
```

**Why it stops the exploit.** The attack needs the malicious asset's `transferFrom` to call
`vault.mint(1)` while `mintMultiple` is still in its transfer loop. With the fix,
`mintMultiple` holds the lock during that loop, so the nested `mint` fails its check with
`Reentrant call`. The revert unwinds the callback, the transfer and `mintMultiple`, so `run()`
reverts: `rebaseCount` stays 0 (it was 1 on the original code) and no re-entrant call ever sees
the unsettled `temporaryImbalance`. Calls made outside a vault call are unaffected.

**Provenance.** Origin's commit added `nonReentrant` to `mint`, `mintMultiple`, `redeem`,
`redeemAll`, `allocate` and `rebase`. The same commit made `mintMultiple` revert on unsupported
assets and zero amounts, and minted OUSD before the transfers. This model's `VaultCore` has only
`mintMultiple` and `mint` and no asset registry, so the patch adopts the guard on those two
functions and leaves the rest of the commit out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/18201-reentrancy-and-untrusted-contract-call-in-mintmultiple-diffi.sol](patch/src/test/18201-reentrancy-and-untrusted-contract-call-in-mintmultiple-diffi.sol);
[test/18201-reentrancy-and-untrusted-contract-call-in-mintmultiple-diffi_patch.sol](test/18201-reentrancy-and-untrusted-contract-call-in-mintmultiple-diffi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the callback re-enters `mint`, `rebaseCount` = 1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Reentrant call` |
| `test_patched_callbackCannotReenter` (same steps, state checked) | PASS: `mintMultiple` reverts; `rebaseCount` 0, `temporaryImbalance` 0, the asset's `calledBack` flag rolled back |
| `test_patched_mintMultipleAndMintStillWork` (vault still works) | PASS: `mintMultiple` with two honest assets pulls 100 and 250 and settles the imbalance to 0; the lock is released, so two later `mint` calls succeed (`rebaseCount` 2, imbalance 10) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the guarded vault. "Go to the fix" stops on the `mintMultiple` call in
`Exploit` (line 76) that now reverts. `VaultCore` is created during the run and has no separate
source view, so the guard itself sits higher up in the same file: `nonReentrant` on lines 12
and 24, and the check that reverts on line 42.

## How to reproduce

```bash
cd evm-hack-registry/18201-reentrancy-and-untrusted-contract-call-in-mintmultiple-diffi_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/18201-reentrancy-and-untrusted-contract-call-in-mintmultiple-diffi.md)
- [Trail of Bits Origin Dollar review](https://github.com/trailofbits/publications/blob/master/reviews/OriginDollar.pdf)
- [Synthetic test](test/18201-reentrancy-and-untrusted-contract-call-in-mintmultiple-diffi.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/OriginDollar.pdf*
