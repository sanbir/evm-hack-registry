# Uniswap The Compact — incorrect emissary storage slot breaks authorization

> **Vulnerability classes:** vuln/access-control/auth-bypass · vuln/loss-of-funds/direct-drain · vuln/storage/slot-collision

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/61280-incorrect-storage-slot-derivation-breaks-authorization-spear_exp.sol](test/61280-incorrect-storage-slot-derivation-breaks-authorization-spear_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61280-incorrect-storage-slot-derivation-breaks-authorization-spear.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `severity/high` · `sector/bridge` · `sector/dex` · `platform/spearbit` · `frozen-funds` · `direct-drain` · `bridge-sender-auth`

---

## Key info

| | |
|---|---|
| **Impact** | **CRITICAL/HIGH** — emissary config slot ignores sponsor; attacker sets emissary for any user and claims their resource locks |
| **Protocol** | Uniswap The Compact — `EmissaryLib._getEmissaryConfig` |
| **Vulnerable code** | Assembly packs sponsor at `0x14` then `mstore(0x20, lockTag)` overwrites it before `keccak256(0x1c, 0x24)` |
| **Bug class** | Storage slot collision / broken authorization domain |
| **Finding** | Spearbit Uniswap The Compact May 2025 · #61280 · reporter **Philogy** |
| **Report** | [Uniswap-The-Compact-Spearbit-Security-Review-May-2025](https://github.com/spearbit/portfolio/blob/master/pdfs/Uniswap-The-Compact-Spearbit-Security-Review-May-2025.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/61280-incorrect-storage-slot-derivation-breaks-authorization-spear.md) |
| **Status** | Audit finding — fixed in commit `3caea0b7`. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Emissary config slots must be keyed by `(scope, sponsor, lockTag)`.
2. Buggy packing writes `lockTag` over the memory region holding `sponsor`.
3. All sponsors share one config per `lockTag`.
4. Attacker `assignEmissary` then `claimAsEmissary` steals any open lock for that tag. Fix: non-overlapping pack + hash `0x30` bytes including sponsor.

---

## The vulnerable code

```solidity
assembly ("memory-safe") {
    mstore(0x14, sponsor)
    mstore(0, scope)
    mstore(0x20, lockTag) // overwrites sponsor
    slot := keccak256(0x1c, 0x24) // @> VULN
}
// FIX: mstore(0x00, scope4); mstore(0x04, sponsor); mstore(0x24, lockTag);
//      slot := keccak256(0x00, 0x30)
```

---

## Root cause

`mstore(0x14, sponsor)` places the 20-byte address so its bytes begin at `0x20`. The subsequent `mstore(0x20, lockTag)` clobbers them. The hashed region therefore never contains the sponsor, so `msg.sender` is not part of the authorization domain.

## Preconditions

- Victim has locked balance under a `lockTag`.
- Attacker can call `assignEmissary` (permissionless for own sponsor — but slot is shared).

## Attack walkthrough

1. Victim deposits 100 LOCK under `lockTag`.
2. Attacker `assignEmissary(lockTag, attacker)` — writes the shared slot.
3. `getEmissary(victim, lockTag) == attacker`.
4. Attacker `claimAsEmissary(victim, lockTag, attackerRecv, 100)` drains the lock.

## Diagrams

```mermaid
sequenceDiagram
    participant Victim
    participant Compact as TheCompact
    participant Attacker
    Victim->>Compact: deposit lockTag 100 LOCK
    Attacker->>Compact: assignEmissary lockTag self
    Note over Compact: shared slot ignores sponsor
    Attacker->>Compact: claimAsEmissary victim
    Compact-->>Attacker: 100 LOCK
```

## Impact

Any open resource lock for a given `lockTag` can be stolen once an attacker assigns the shared emissary. Affects all users; already-assigned emissaries only delay the attack until a reschedule window.

## Sources

- [AuditVault finding #61280](https://github.com/Auditware/AuditVault/blob/main/findings/61280-incorrect-storage-slot-derivation-breaks-authorization-spear.md)
- [Spearbit Uniswap The Compact May 2025](https://github.com/spearbit/portfolio/blob/master/pdfs/Uniswap-The-Compact-Spearbit-Security-Review-May-2025.pdf)
- Reduced source: `EmissaryLib.sol#L65-L84` — fixed in Uniswap Labs commit `3caea0b7`

## Fix

**Hash sponsor into the emissary config storage slot.** `_emissarySlot` still hashes 36 bytes from offset `0x1c`, but `lockTag` is written at `0x34` instead of `0x20`, so the keccak input is scope + sponsor + lockTag. `_EMISSARY_SCOPE` is the full 4-byte value `0x2d5c707e`. Storage layout and the external interface stay the same. This is the packing Uniswap shipped ([commit 3caea0b7](https://github.com/Uniswap/the-compact/commit/3caea0b70c88d6c9c750dd94e990e70e27e4da66)).

```diff
-    uint256 private constant _EMISSARY_SCOPE = 0x2d5c707;
+    uint256 private constant _EMISSARY_SCOPE = 0x2d5c707e;
...
-            mstore(0x14, sponsor) // Offset 0x14 (20 bytes): Store 20-byte sponsor address
-            mstore(0, scope) // Offset 0 (0 bytes): Store 4-byte scope value
-            mstore(0x20, lockTag) // Offset 0x20 (12 bytes): Store 12-byte lock tag
-            // Compute storage slot from packed data.
-            // Intended: scope + sponsor + lockTag. Actual: sponsor wiped by lockTag.
-            slot := keccak256(0x1c, 0x24) // @> VULN: lockTag at 0x20 overwrites sponsor — slot ignores sponsor, so any caller shares one emissary config per lockTag
+            mstore(0x14, sponsor) // 20-byte sponsor at 0x20
+            mstore(0, scope) // 4-byte scope at 0x1c
+            mstore(0x34, lockTag) // 12-byte lockTag at 0x34; does not overwrite sponsor
+            // Hash 0x24 bytes from 0x1c: scope + sponsor + lockTag
+            slot := keccak256(0x1c, 0x24)
+            mstore(0x34, 0) // clear lockTag overflow into the free-memory pointer
```

**Why it stops the exploit.** The attacker still calls `assignEmissary(LOCK_TAG, self)`, but that write now lands in the attacker's own slot. `getEmissary(victim, LOCK_TAG)` hashes the victim address, returns `address(0)`, and `run()` reverts on `require(..., "shared slot")`. `claimAsEmissary` never runs: the victim lock stays 100 LOCK, the Compact still holds 100 LOCK, and the attacker receiver holds 0.

**Provenance.** Spearbit recommended packing scope at `0x00`, sponsor at `0x04`, and `lockTag` at `0x24`, then hashing `0x30` bytes. The comment under `_emissarySlot` in the original PoC, and the TL;DR line that says to hash `0x30` bytes, describe that recommendation. Uniswap instead kept `keccak256(0x1c, 0x24)` and moved `lockTag` to `0x34` so it no longer overwrites the sponsor. The patch follows the shipped commit.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61280-incorrect-storage-slot-derivation-breaks-authorization-spear.sol](patch/src/test/61280-incorrect-storage-slot-derivation-breaks-authorization-spear.sol); [test/61280-incorrect-storage-slot-derivation-breaks-authorization-spear_patch.sol](test/61280-incorrect-storage-slot-derivation-breaks-authorization-spear_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sharedEmissarySlotDrainsLock` (control, original code) | PASS: attacker drains 100 LOCK; victim lock is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `shared slot`; victim keeps 100 LOCK, receiver holds 0 |
| `test_patched_emissaryIsolatedAndClaimWorks` (functionality) | PASS: two sponsors keep separate emissaries; assigned emissary claims 40 of 100 LOCK |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Compact. "Go to the fix" stops on the keccak that now includes the victim sponsor, just before `run()` reverts on `shared slot`.
