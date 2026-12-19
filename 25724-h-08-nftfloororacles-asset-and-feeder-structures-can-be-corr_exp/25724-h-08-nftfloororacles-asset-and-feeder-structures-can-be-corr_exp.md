# ParaSpace: uint8 asset index truncates past 255 assets, colliding slots

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting · vuln/price
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/25724-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr.md -->

## Root cause

assetFeederMap[_asset].index = uint8(assets.length - 1) (L176) truncates once more than 256 assets exist: asset #257 gets index uint8(256)==0, colliding with asset #1. On removal, `uint8 assetIndex = assetFeederMap[_asset].index` reads that collided 0, so `delete assets[0]` zeroes asset #1's slot while it stays registered — a corrupted oracle registry.

```solidity
    {
        assetFeederMap[_asset].registered = true;
        assets.push(_asset);
        assetFeederMap[_asset].index = uint8(assets.length - 1); // @> truncates: asset #257 gets index uint8(256)==0, colliding with asset #1
        emit AssetAdded(_asset);
    }
```

## Why it's exploitable here

After 257 distinct assets are registered, uint8 index truncation makes asset #257's stored index (uint8(256)==0) collide with asset #1's index 0; calling removeAsset(asset#257) then executes delete assets[0], zeroing the EXISTING asset #1's array slot while asset #1 stays registered in assetFeederMap — an internally inconsistent, corrupted oracle registry (mispricing / loss of admin control / DoS).

## Attack path

```mermaid
flowchart TD
  S0["Setup: role revocation helper"]
  S1["Guard: asset must not exist"]
  S2["Guard: feeder must not exist"]
  S3["Enter removeAsset"]
  S4["uint8 cast truncates the index"]
  H["assetFeederMap'_asset'.index = uint8(assets.length - 1) (L176) truncat"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L45** — Setup: role revocation helper: Setup: `_roles[role][account] = false` is access-control plumbing used while wiring up the oracle's admin and feeder roles.
2. **L129** — Guard: asset must not exist: Setup: `onlyWhenAssetNotExisted` limits registration to new assets, but checks the map — not the truncated array index — so it misses collisions.
3. **L140** — Guard: feeder must not exist: Setup: registration also requires the feeder be new — routine wiring that runs for each of the 257 assets being added.
4. **L149** — Enter removeAsset: `removeAsset` is the sink: it reads the asset's stored `index` and runs `delete assets[index]`, where a collided index corrupts the registry.
5. **L176** — uint8 cast truncates the index: Root cause: casting `assets.length - 1` to `uint8` wraps past 255, so asset #257 stores index 0, colliding with asset #1's slot.
6. **L177** — Emit AssetAdded event: The asset logs as added while its map entry holds a truncated index that silently aliases an earlier asset's array slot.
7. **L204** — Same truncation for feeders: The identical `uint8(feeders.length - 1)` cast corrupts the feeder registry the same way once more than 256 feeders exist.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 25724-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **After 257 distinct assets are registered, uint8 index truncation makes asset #257's stored index (uint8(256)==0) collide with asset #1's index 0; calling removeAsset(asset#257) then executes delete assets[0], zeroing the EXISTING asset #1's array slot while asset #1 stays registered in assetFeederMap — an internally inconsistent, corrupted oracle registry (mispricing / loss of admin control / DoS).**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Store asset and feeder indices as uint32.** `FeederRegistrar.index` and `FeederPosition.index` widen from `uint8` to `uint32`, and `_addAsset`, `_removeAsset`, `_addFeeder`, and `_removeFeeder` keep that width. Field order is unchanged, and each index stays in its existing packed slot. `addAssets`, `removeAsset`, `addFeeders`, and `removeFeeder` keep their signatures. The public `assetFeederMap` getter's index component becomes `uint32`, which this widening requires. `_removeAsset` still `delete`s the slot and does not pop. `NFTFloorOracleFixed` is left as the PoC's control.

```diff
 struct FeederRegistrar {
     bool registered;
-    uint8 index; // @> uint8 caps the asset registry at 255 slots; index wraps past that
+    uint32 index; // 32-bit index: asset #257 stores 256, it does not wrap to 0
     bool paused;
     mapping(address => PriceInformation) feederPrice;
 }

 struct FeederPosition {
     bool registered;
-    uint8 index;
+    uint32 index;
 }

         assets.push(_asset);
-        assetFeederMap[_asset].index = uint8(assets.length - 1); // @> truncates: asset #257 gets index uint8(256)==0, colliding with asset #1
+        assetFeederMap[_asset].index = uint32(assets.length - 1); // full index: asset #257 stores 256, not uint8(256) == 0
         emit AssetAdded(_asset);

-        uint8 assetIndex = assetFeederMap[_asset].index;
-        delete assets[assetIndex]; // @> with a collided index, this zeroes the WRONG (existing) asset's slot
+        uint32 assetIndex = assetFeederMap[_asset].index;
+        delete assets[assetIndex]; // this asset's own slot; the index above is not truncated

         feeders.push(_feeder);
-        feederPositionMap[_feeder].index = uint8(feeders.length - 1); // @> same uint8 truncation on the feeder registry
+        feederPositionMap[_feeder].index = uint32(feeders.length - 1); // full feeder index, same 32-bit width

-        uint8 feederIndex = feederPositionMap[_feeder].index;
+        uint32 feederIndex = feederPositionMap[_feeder].index;
```

**Why it stops the exploit.** `run()` still registers the same 257 assets and calls `removeAsset` on asset #257. That asset's stored index is 256, so `delete assets[256]` clears its own slot. `assets[0]` stays asset #1 (`0x0000000000000000000000000000000000001000`) and asset #1 stays registered. The exploit then hits `require(buggySlotZeroed, "asset #1 array slot not corrupted")` and reverts. The 1 ether `CORRUPT-ASSET` mint never runs, and the sink's balance of that token stays 0.

**Provenance.** This is the mitigation in Code4rena's ParaSpace report for H-08 ([report](https://code4rena.com/reports/2022-11-paraspace), [issue 482](https://github.com/code-423n4/2022-11-paraspace-findings/issues/482)): widen both index fields and the casts in `_addAsset` and `_addFeeder` to `uint32`. The contest snapshot and that thread still show `uint8`; no shipped fix commit was found. The report also says to consider swap-and-pop in `_removeAsset`. That part is not in this patch: the demonstrated bug is the truncating cast, and `_removeFeeder`'s existing swap does not update the moved feeder's index (a separate finding). The locals that read the index are widened as well; leaving them as `uint8` would truncate the value again on removal. The exploit's `buggyAsset257Index` observation is widened from `uint8` to `uint32` so the patched file compiles against the getter. The attack calls are unchanged.

**Verified with Foundry.** The patched copy is [patch/src/test/25724-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr.sol](patch/src/test/25724-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr.sol). [test/25724-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr_patch.sol](test/25724-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr_patch.sol) runs the same `Exploit` against it. The control is the original test.

```bash
cd 25724-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_uint8IndexTruncation_corruptsExistingAsset` (control, original code) | PASS: asset #257's index is 0, `assets[0]` is zero while asset #1 stays registered, length stays 257, sink holds 1 ether of `CORRUPT-ASSET` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `asset #1 array slot not corrupted`; on the same adds and remove, asset #257's index is 256 and `assets[0]` is still `0x1000` |
| `test_patched_removalPast255KeepsEarlierEntries` (functionality) | PASS: removing the middle of 3 assets leaves the neighbors registered; removing feeder #257 of 257 leaves feeder #1 (`0xA000`) at `feeders[0]` with `UPDATER_ROLE`, and `feeders(256)` reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed oracle. "Go to the fix" stops on the `uint32` index write for asset #257, which stores 256.
