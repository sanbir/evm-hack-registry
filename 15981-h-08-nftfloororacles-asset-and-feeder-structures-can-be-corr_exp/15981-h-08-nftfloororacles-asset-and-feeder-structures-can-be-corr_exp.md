# ParaSpace — [H-08] NFTFloorOracle asset and feeder structures can be corrupted

> **Vulnerability classes:** wrong-condition · data-corruption · uint8 truncation

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/15981-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr.md -->
<!-- date: 2022-11 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `severity/high` · `sector/lending` · `sector/nft` · `sector/oracle` · genome: `wrong-condition` · `data-corruption/price-manipulation` · `access-roles`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — `uint8` index wrap past 255 permanently corrupts asset/feeder maps |
| **Protocol** | [ParaSpace](https://code4rena.com/reports/2022-11-paraspace) |
| **Vulnerable code** | `NFTFloorOracle._addAsset` / `_addFeeder` — `uint8(assets.length - 1)` |
| **Bug class** | Unsafe downcast of array index |
| **Finding** | Code4rena 2022-11-paraspace · #15981 (H-08) · reporter **Jeiwan** |
| **Note** | #25724 is the same root cause (deferred as duplicate) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Asset indices stored as `uint8`; `assets` never shrinks on remove (`delete` only).
2. After 256 assets, the next add stores `uint8(256) == 0`.
3. `removeAsset` then zeros the wrong slot — oracle structures permanently broken.

---

## The vulnerable code

```solidity
assets.push(_asset);
assetFeederMap[_asset].index = uint8(assets.length - 1); // @> VULN: truncates once length > 255
// FIX: use uint32/uint256 index
```

---

## Diagrams

```mermaid
flowchart TD
    A["assets length grows forever"] --> B["length hits 257"]
    B --> C["uint8 length-1 wraps to 0"]
    C --> D["removeAsset deletes assets 0"]
    D --> E["Wrong asset wiped; map desynced"]
```

---

## Impact

Inability to correctly address assets/feeders → oracle malfunction and collateral mispricing.

## Remediation

Widen index type to `uint32`/`uint256`; pop assets on remove like feeders.

## Fix

**Store the asset index as uint32 so it cannot wrap past 255.** The `index` field of
`FeederRegistrar` becomes `uint32`, and `_addAsset` stores `uint32(assets.length - 1)`. The local in
`_removeAsset`, the `indexOf` return type and the cast in the `seedAssets` helper follow the new
type. Nothing else changes: removal still deletes the slot, and no function is added or removed.

```diff
     struct FeederRegistrar {
         bool registered;
-        uint8 index;
+        uint32 index; // FIX: was uint8, which wrapped past 255
         bool paused;
     }
@@
-    function indexOf(address a) external view returns (uint8) {
+    function indexOf(address a) external view returns (uint32) {
         return assetFeederMap[a].index;
     }
@@
         assets.push(_asset);
-        assetFeederMap[_asset].index = uint8(assets.length - 1); // @> VULN: uint8 truncates once length > 255
+        assetFeederMap[_asset].index = uint32(assets.length - 1); // FIX: uint32 index, no wrap at 256
@@
         require(assetFeederMap[_asset].registered, "missing");
-        uint8 assetIndex = assetFeederMap[_asset].index;
+        uint32 assetIndex = assetFeederMap[_asset].index;
         delete assets[assetIndex];
@@
             assets.push(a);
-            assetFeederMap[a].index = uint8(assets.length - 1);
+            assetFeederMap[a].index = uint32(assets.length - 1);
```

**Why it stops the exploit.** The exploit seeds 256 assets, then adds a 257th. On the original code its
index is stored as `uint8(256) == 0`, so removing it deletes `assets[0]` (the asset `0x1`), whose map
entry still says it is registered at index 0. With the fix the new asset's index is 256, its real
slot. The run's check that the index wrapped (`require(wrapped == 0)`) reverts with
`should wrap to 0` and nothing is removed. Done directly on the patched oracle, the same add and
remove clear slot 256 and leave `0x1` at slot 0 with index 0.

**Provenance.** The Code4rena recommendation for H-08 (Jeiwan,
[issue #482](https://github.com/code-423n4/2022-11-paraspace-findings/issues/482)): widen the index
to `uint32` and cast with `uint32(...)` in `_addAsset` and `_addFeeder`. The issue has no sponsor
response or fix PR, and `NFTFloorOracle.sol` on ParaSpace's main branch
([para-space/paraspace-core](https://github.com/para-space/paraspace-core/blob/main/contracts/misc/NFTFloorOracle.sol))
still stores `uint8` indices, so there is no shipped fix to copy. This PoC has no feeders, so the patch
widens the asset path only. The recommendation also suggests swap-and-pop removal of `assets`; it is
left out because with a `uint32` index the delete-only removal already clears the right slot. In the
patched copy of the `Exploit`, the local that receives `indexOf()` changes from `uint8` to `uint32`
so it compiles; the run is otherwise the same.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/15981-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr.sol](patch/src/test/15981-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr.sol);
[test/15981-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr_patch.sol](test/15981-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: asset #257 gets index 0, `removeAsset` zeroes `assets[0]` while `0x1` stays registered |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `should wrap to 0`; 256 assets, `0x1` at slot 0; a direct add and remove of asset #257 uses index 256 and clears only slot 256 |
| `test_patched_addRemoveKeepsIndicesPast255` (functionality) | PASS: add/remove of three assets; with 300 entries every index equals its slot; removing the asset at slot 299 leaves slot 43 (where `uint8` would have pointed) intact; re-adding it gives index 300 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed oracle. "Go to the fix" stops on the line in `_addAsset` that now stores
index 256 instead of 0.

## Sources

- [AuditVault #15981](https://github.com/Auditware/AuditVault/blob/main/findings/15981-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr.md)
- [Code4rena 2022-11-paraspace](https://code4rena.com/reports/2022-11-paraspace)
- `code-423n4/2022-11-paraspace@c6820a2` `paraspace-core/contracts/misc/NFTFloorOracle.sol`
