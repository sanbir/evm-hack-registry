# RipIt: burnPacketFromInventory swap-pops the tail packet into the burned slot but never updates t

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62594-h-01-missing-index-updates-in-burnpacketfrominventory-cause.md -->

## Root cause

burnPacketFromInventory swap-pops the tail packet into the burned slot but never updates the moved packet's _packetInventoryIdx, so a later burn of that moved packet reads a stale out-of-bounds index and reverts with Panic(0x32) — the packet becomes permanently unremovable (inventory DoS).

```solidity
        uint256 idx = _packetInventoryIdx[packetId];

        _packetInventory[packetTypeId][idx] = _packetInventory[packetTypeId][_packetInventory[packetTypeId].length - 1];
        _packetInventory[packetTypeId].pop(); // @> swap-pop removes the entry but never sets _packetInventoryIdx[movedPacket]=idx nor deletes _packetInventoryIdx[packetId] — the moved packet's index goes stale (OOB)
    }

```

## Why it's exploitable here

burnPacketFromInventory swap-pops the tail packet into the burned slot but never updates the moved packet's _packetInventoryIdx, so a later burn of that moved packet reads a stale out-of-bounds index and reverts with Panic(0x32) — the packet becomes permanently unremovable (inventory DoS).

## Attack path

```mermaid
flowchart TD
  S0["Append packet to inventory"]
  S1["Swap tail into burned slot"]
  S2["Pop tail, leave stale index"]
  S3["View inventory length"]
  S4["Read packet at index"]
  H["burnPacketFromInventory swap-pops the tail packet into the burned slot"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L69** — Append packet to inventory: Setup: `push` adds a newly-minted packet id to the type's inventory array.
2. **L78** — Swap tail into burned slot: Overwrites the burned packet's slot with the array's last element — the swap half of a swap-and-pop removal.
3. **L79** — Pop tail, leave stale index: Root-cause bug: `pop()` drops the tail but the moved packet's `_packetInventoryIdx` is never updated, so its stored index is now stale/out-of-bounds.
4. **L83** — View inventory length: `inventoryLength` returns the current packet count — used to bound later index reads.
5. **L87** — Read packet at index: `inventoryAt` returns the packet id stored at a given array position.
6. **L91** — Look up a packet's stored index: `idxOf` returns the packet's cached `_packetInventoryIdx` — the very value left stale after the swap-pop, causing the later out-of-bounds burn.
7. **L100** — Packet type constant: Setup: fixes `packetTypeId` to 1 for this demo inventory.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62594-h-01-missing-index-updates-in-burnpacketfrominventory-cause_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **burnPacketFromInventory swap-pops the tail packet into the burned slot but never updates the moved packet's _packetInventoryIdx, so a later **. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Write the moved packet's new index and delete the burned packet's index.** `burnPacketFromInventory`
still swaps the last packet into the burned slot and pops the tail. It now reads the last packet id
once, sets that packet's `_packetInventoryIdx` to the slot it moved into, and deletes the burned
packet's entry. Nothing else changes: the storage layout, the interface and `addPacketsToInventory`
are as before.

```diff
     function burnPacketFromInventory(uint256 packetId) external {
         uint256 idx = _packetInventoryIdx[packetId];
-
-        _packetInventory[packetTypeId][idx] = _packetInventory[packetTypeId][_packetInventory[packetTypeId].length - 1];
-        _packetInventory[packetTypeId].pop(); // @> swap-pop removes the entry but never sets _packetInventoryIdx[movedPacket]=idx nor deletes _packetInventoryIdx[packetId] — the moved packet's index goes stale (OOB)
+        uint256 lastPacketId = _packetInventory[packetTypeId][_packetInventory[packetTypeId].length - 1];
+        _packetInventory[packetTypeId][idx] = lastPacketId;
+        _packetInventoryIdx[lastPacketId] = idx; // FIX: the moved packet's index follows it to its new slot
+        delete _packetInventoryIdx[packetId]; // FIX: the burned packet's index is cleared
+        _packetInventory[packetTypeId].pop();
     }
```

**Why it stops the exploit.** The run seeds P1, P2 and P3 (indexes 0, 1, 2) and burns P1, which
moves P3 into slot 0. On the original code P3's index stays at 2 while the array shrinks to length
2, so burning P3 reads slot 2 and reverts with `Panic(0x32)`. With the fix P3's index becomes 0, the
burn of P3 succeeds and leaves only P2. The run's check that the burn reverted fails with
`harm not reproduced: buggy burn of moved packet must revert (OOB)`, the whole run is rolled back
and the sink holds 0 LOCKED-PACKET. Writing the moved index before deleting the burned one also
covers burning the tail packet, where both ids are the same and the entry ends up deleted.

**Provenance.** Pashov Audit Group's
[RipIt review](https://github.com/pashov/audits/blob/master/team/md/RipIt-security-review_2025-05-10.md)
(H-01) recommends exactly these two writes, and the report marks the finding Resolved. Its
fixes-review commit is in the RipIt repository, which is not public, so the shipped change could not
be read; the patch applies the recommended diff as written.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62594-h-01-missing-index-updates-in-burnpacketfrominventory-cause.sol](patch/src/test/62594-h-01-missing-index-updates-in-burnpacketfrominventory-cause.sol);
[test/62594-h-01-missing-index-updates-in-burnpacketfrominventory-cause_patch.sol](test/62594-h-01-missing-index-updates-in-burnpacketfrominventory-cause_patch.sol)
runs the same `Exploit` against it.

```bash
cd 62594-h-01-missing-index-updates-in-burnpacketfrominventory-cause_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_movedPacketBecomesPermanentlyUnremovable` (control, original code) | PASS: after burning P1 the length is 2 and P3's index is still 2; burning P3 reverts; 1 LOCKED-PACKET marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `harm not reproduced: …`; 0 marked; on the same sequence P3's index is 0 and P3 burns, leaving P2 at index 0 |
| `test_patched_inventoryIndicesStayConsistent` (functionality) | PASS: burns from the tail, head and middle plus re-adding P3 and adding P4 keep every recorded index equal to its slot; the inventory drains to 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed store. "Go to the fix" stops on the line that sets P3's index to 0 after
the swap.
