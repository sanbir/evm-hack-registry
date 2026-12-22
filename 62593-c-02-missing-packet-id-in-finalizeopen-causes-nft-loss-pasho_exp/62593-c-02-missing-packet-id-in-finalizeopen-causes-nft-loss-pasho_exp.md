# C-02: Missing packet ID in finalizeOpen causes NFT loss

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62593-c-02-missing-packet-id-in-finalizeopen-causes-nft-loss-pasho.md -->
<!-- date: 2025-05 -->

| Field | Value |
|-------|-------|
| Protocol | RipIt |
| Severity | high |
| Source | AuditVault / https://github.com/pashov/audits/blob/master/team/md/RipIt-security-review_2025-05-10.md |
| Harm | Packet NFT stuck in contract; INSTANT_OPEN reverts; user loses NFT with no cards |

## TL;DR

Packet NFT stuck in contract; INSTANT_OPEN reverts; user loses NFT with no cards

## Vulnerable code

See the synthetic reproduction in `test/62593-c-02-missing-packet-id-in-finalizeopen-causes-nft-loss-pasho.sol` — the blamed line is marked `// @> VULN`.

## Root cause

Faithful reduction of the AuditVault finding. The vulnerable line is preserved so the Playground locator points at the real bug, not scaffolding.

## Attack walkthrough

1. Deploy the reduced protocol pieces via the `Exploit` constructor.
2. `run()` performs the attack end-to-end and `require`s the harm.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable
    participant T as Target
    A->>V: trigger vulnerable path
    V->>V: @> VULN line executes
    V->>T: harm materializes
    A->>A: assert harm
```

## Impact

Packet NFT stuck in contract; INSTANT_OPEN reverts; user loses NFT with no cards

## Taxonomy

- severity/high
- sector/nft
- platform/auditvault

## Fix

**Put the packet being opened into packetIds before adding it to inventory.** For an
INSTANT_OPEN burn, `finalizeOpen()` now writes `packetIds[0] = packetId` before it calls
`packetStore.addPacketsToInventory(packetIds)`. Only that branch of `finalizeOpen()` changes
(one statement plus the two comments around it); storage layout and the external interface
stay the same.

```diff
             uint256[] memory packetIds = new uint256[](1);
-            // Missing: packetIds[0] = packetId; FIX: packetIds[0] = packetId;
-            // packetIds[0] remains 0 -> addPacketsToInventory reverts InvalidPacketType(0)
-            packetStore.addPacketsToInventory(packetIds); // @> VULN: array never assigned packetId
+            packetIds[0] = packetId; // FIX: pass the packet being opened, not a zero-filled array
+            // packetIds[0] is now packetId -> addPacketsToInventory validates the real packet
+            packetStore.addPacketsToInventory(packetIds);
         } else {
```

**Why it stops the exploit.** The harm comes from `finalizeOpen()` reverting after
`initiateBurn()` has already pulled the NFT into the Packet contract. On the original code the
array holds `0`, so `addPacketsToInventory` reverts with `InvalidPacketType(0)` and the packet
stays stuck. With the fix the array holds packet 1, the store accepts it and records it, and
`finalizeOpen()` clears the pending burn. The PoC's own check
`require(reverted, "finalizeOpen should revert")` therefore fails and `run()` reverts as a whole: the user keeps the NFT, and
when the same two steps are run one by one the open completes and the packet is in inventory.

**Provenance.** Pashov Audit Group's recommendation for C-02 in the
[RipIt security review](https://github.com/pashov/audits/blob/master/team/md/RipIt-security-review_2025-05-10.md),
adopted as written. The report marks the finding Resolved at fixes review commit `6e3f3fa` of
`ripdotfun/rip-it-core`; that repository is not public, so the shipped code could not be
compared.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62593-c-02-missing-packet-id-in-finalizeopen-causes-nft-loss-pasho.sol](patch/src/test/62593-c-02-missing-packet-id-in-finalizeopen-causes-nft-loss-pasho.sol);
[test/62593-c-02-missing-packet-id-in-finalizeopen-causes-nft-loss-pasho_patch.sol](test/62593-c-02-missing-packet-id-in-finalizeopen-causes-nft-loss-pasho_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `finalizeOpen` reverts, the NFT sits in the Packet contract with the burn still pending |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `finalizeOpen should revert`; the user still owns packet 1; run step by step, `finalizeOpen` succeeds and packet 1 is in inventory |
| `test_patched_instantOpenFinalizes` (honest open) | PASS: mint, `initiateBurn`, `finalizeOpen` completes, packet in inventory, burn cleared |
| `test_patched_finalizeOpenStillManagerOnly` (access control) | PASS: a non-manager call still reverts with `only manager` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the new `packetIds[0] = packetId`
assignment inside `finalizeOpen()`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62593-c-02-missing-packet-id-in-finalizeopen-causes-nft-loss-pasho.md
- Original report: https://github.com/pashov/audits/blob/master/team/md/RipIt-security-review_2025-05-10.md
- Reduced from: pashov/audits RipIt-security-review_2025-05-10 (Packet.finalizeOpen)
