# DYAD — Initialization of DyadXPv2 is impossible (unbounded init loop DoS)

> **Vulnerability classes:** vuln/dos/unbounded-loop · vuln/dos/block-gas-limit · vuln/upgrade-safety/uninitializable-contract · vuln/liveness/permanent-brick

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, `anvil_state.json`
> is a minimal stub. Full trace: [output.txt](output.txt). PoC:
> [test/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g_exp.sol](test/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g.md -->
<!-- date: 2024-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — `DyadXPv2.initialize()` loops over the entire DNFT supply (882 on mainnet) at ~35.6K gas/note, costing >30M gas — more than the mainnet block gas limit. The upgrade's initializer can never be mined, so **DyadXPv2 is permanently un-initializable** and the XP-staking upgrade is bricked. |
| **Protocol** | [DYAD](https://dyadstable.xyz) — collateralized stablecoin; DyadXPv2 is the Kerosene XP-staking module |
| **Vulnerable code** | `DyadXPv2.initialize()` — the eager `for (i = 0; i < dnftSupply; ++i)` loop populating `noteData[i]` |
| **Bug class** | Unbounded loop over on-chain-growing supply → per-tx cost exceeds the block gas limit → uninitializable-after-upgrade |
| **Finding** | Pashov Audit Group — DYAD security review · [H-04] · #41691 |
| **Report** | [Dyad-security-review.md](https://github.com/pashov/audits/blob/master/team/md/Dyad-security-review.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps the
finding's exact offending loop verbatim and wires it to a mock `DNft` reporting the
real mainnet supply (882), so the gas cost the finding predicted becomes a directly
measurable, deterministic number.

### AuditVault taxonomy

- **Tags:** `severity/high` · `platform/pashov` · `sector/staking` · `sector/oracle` · `lang/solidity` · `vuln/dependency/upgradeable-contract` · `novelty/variant` · `misassumption/external-call-is-safe` · `fix/upgrade-dependency` · `has/poc` · `has/github`
- **Genome:** `upgradeable-contract` · `variant` · `permanent` · `timestamp-dependence` · `upgrade-safety`

---

## TL;DR

1. `DyadXPv2` is an upgradeable contract. On upgrade, `initialize()` runs once and
   **must fit inside a single block**.
2. `initialize()` eagerly loops over **every** DNFT (`for i in 0..dnftSupply`),
   writing a `NoteXPData` struct per note and making **two external reads per
   iteration** (`KEROSENE_VAULT.id2asset(i)` and `DYAD.mintedDyad(i)`).
3. On mainnet the DNFT supply is **882**. Each iteration costs ~35.6K gas, so the
   loop consumes **>30M gas** — more than the **30M mainnet block gas limit**.
4. A transaction can never exceed the block gas limit, so `initialize()` can
   **never be included in a block**. The upgrade is **permanently un-initializable**:
   the DyadXPv2 module can never be turned on.
5. Because the cost scales with `dnftSupply`, the situation only gets worse as more
   notes are minted — the brick is permanent and irreversible.

---

## The vulnerable code

The offending loop (verbatim, `DyadXPv2.initialize()`):

```solidity
for (uint256 i = 0; i < dnftSupply; ++i) {        // @> unbounded over the full DNFT supply (882)
    noteData[i] = NoteXPData({
        lastAction: uint40(block.timestamp),
        keroseneDeposited: uint96(KEROSENE_VAULT.id2asset(i)),   // external read #1
        lastXP: noteData[i].lastXP,
        totalXP: noteData[i].lastXP,
        dyadMinted: DYAD.mintedDyad(i)                            // external read #2
    });
}
```

Each iteration writes a fresh multi-slot struct (~2 cold `SSTORE`s) and performs two
external state-reading calls. The finding measured **~35.6K gas/iteration**
(`3.130682e6` gas for 88 iterations), so `882 × 35.6K ≈ 3.14e7` > `3e7` (30M) — the
block gas limit.

---

## Root cause

The initializer does **O(supply)** work in a single transaction. Any per-transaction
computation whose cost grows with an on-chain, permissionlessly-growing quantity
(here the DNFT supply) eventually crosses the block gas limit and becomes unmineable.
Because this is the **upgrade's one-shot initializer**, crossing that threshold does
not merely make one call expensive — it makes the entire upgrade impossible to
activate, with no recovery path.

## Preconditions

- The DNFT supply is large enough that `supply × per-note-cost > block gas limit`
  (already true at 882 notes on mainnet).
- `initialize()` is a one-shot initializer that must complete atomically in one tx
  (mirrors the OpenZeppelin `initializer` modifier).

## Attack walkthrough

There is no "attacker" — the harm is a self-inflicted liveness brick that manifests
the moment the team attempts the upgrade. From [output.txt](output.txt):

1. Deploy the reduced `DyadXPv2` wired to a mock `DNft` reporting the real mainnet
   supply of **882**.
2. Call `initialize()` under a huge **local** gas budget (only possible in a VM —
   never in a real 30M block) and measure the gas consumed.
3. **Measured: 45,056,384 gas** — far above the **30,000,000** block gas limit.
   On mainnet the transaction would revert out-of-gas / could never be included.
4. **Control:** the *same* `initialize()` with a small **50-note** supply costs only
   **2,573,189 gas** (fits comfortably in a block). Extrapolating its per-note cost to
   882 notes gives **45,390,366 gas** — proving the brick is caused by the O(supply)
   loop, not by fixed overhead.

> The absolute gas magnitude here (45M) is higher than the finding's on-fork estimate
> (~31M) because the reduced mocks make every note a clean fresh `SSTORE`; the bug
> class and the crossing of the 30M block gas limit are faithful either way — the
> point is `init cost > block gas limit`.

## Diagrams

```mermaid
flowchart TD
    A[Team upgrades proxy -> DyadXPv2] --> B[upgradeToAndCall runs initialize once]
    B --> C[for i in 0..dnftSupply]
    C --> D["write NoteXPData[i] (2 cold SSTOREs)"]
    C --> E["id2asset(i) + mintedDyad(i) (2 external reads)"]
    D --> F{cumulative gas > 30M block limit?}
    E --> F
    F -- "supply = 882: yes, ~45M" --> G[tx unmineable -> initialize can never complete]
    G --> H[DyadXPv2 permanently un-initializable -> upgrade bricked]
    F -- "supply = 50: no, ~2.6M" --> I[initializes fine -> proves it is the supply-scaling loop]
```

```mermaid
sequenceDiagram
    participant T as Team (upgrade)
    participant P as Proxy
    participant X as DyadXPv2.initialize
    participant K as KeroseneVault
    participant D as Dyad
    T->>P: upgradeToAndCall(impl, initialize(...))
    P->>X: initialize()
    loop 882 times (per DNFT)
        X->>K: id2asset(i)
        X->>D: mintedDyad(i)
        X->>X: SSTORE noteData[i]
    end
    Note over X: cumulative gas ~45M > 30M block limit
    Note over T,X: tx can never be mined -> upgrade never activates
```

## Remediation

Do not loop across the entire `dnftSupply` on initialization. Options:

- Populate `noteData[i]` **lazily** on each note's first interaction, so init cost is
  O(1).
- Or provide a **bounded, caller-paged** batch initializer (`initializeRange(from, to)`)
  that the team calls across multiple transactions, each well under the block gas
  limit.

(The exact fix is out of scope for this reduced repro; the finding recommends "not
looping across the entire dnftSupply on initialization.")

## Fix

**Snapshot one note at a time instead of looping the DNFT supply.** `initialize` only sets `initialized`. `syncNote(id)` writes the same `NoteXPData` fields the loop wrote, for one id. Storage is unchanged. `initialize(address)` keeps its signature; `syncNote` is the added path.

```diff
     function initialize(address) external {
         require(!initialized, "already initialized"); // stand-in for OZ `initializer`
-        initialized = true;
+        initialized = true; // FIX: O(1). syncNote(id) snapshots one note; dnftSupply is not walked.
+    }
-
-        uint256 dnftSupply = DNFT.totalSupply();
-
-        // FIX: do NOT eagerly loop the entire dnftSupply on initialization.
-        //      Populate noteData lazily on each note's first interaction (or in
-        //      bounded, caller-paged batches) so init cost is O(1), not O(supply).
-        for (uint256 i = 0; i < dnftSupply; ++i) { // @> VULN: unbounded loop over full DNFT supply (882 mainnet) -> initialize() burns >30M gas -> exceeds block gas limit -> upgrade permanently un-initializable
-            noteData[i] = NoteXPData({
-                lastAction: uint40(block.timestamp),
-                keroseneDeposited: uint96(KEROSENE_VAULT.id2asset(i)),
-                lastXP: noteData[i].lastXP,
-                totalXP: noteData[i].lastXP,
-                dyadMinted: DYAD.mintedDyad(i)
-            });
-        }
+    /// @notice Snapshot one note. Same fields the old initializer wrote, for a
+    ///         single id, so the cost does not grow with the DNFT supply.
+    function syncNote(uint256 i) external {
+        require(initialized, "not initialized");
+        require(i < DNFT.totalSupply(), "id out of range");
+        NoteXPData memory cur = noteData[i];
+        noteData[i] = NoteXPData({
+            lastAction: uint40(block.timestamp),
+            keroseneDeposited: uint96(KEROSENE_VAULT.id2asset(i)),
+            lastXP: cur.lastXP,
+            totalXP: cur.lastXP,
+            dyadMinted: DYAD.mintedDyad(i)
+        });
     }
```

**Why it stops the exploit.** `run()` still calls `initialize` on the 88-note sample and multiplies `(gas used / 88)` by 882. With the loop gone, that gas window is 25,857, and `25,857 / 88 * 882 = 258,426`, under the 30,000,000 block gas limit. `require(mainnetCost > BLOCK_GAS_LIMIT)` reverts with `not a DoS: full-supply init fits inside a block`. The revert rolls the run back, so `initialized` is false and note 0 was not written. A direct 882-note `initialize` through the same window also costs 25,857 gas. `noteData[0]` and `noteData[881]` stay at zero. Calling `initialize` from the test contract, whose `gasleft` delta includes that call, costs 44,782 gas at 882 notes.

**Provenance.** This is the lazy option named in the Remediation section, which is what Pashov H-04 recommends: do not loop the entire `dnftSupply` on initialization ([DYAD security review](https://github.com/pashov/audits/blob/master/team/md/Dyad-security-review.md)). The report gives no code diff and no client response. `DyadXPv2.initialize` still loops `0..dnftSupply` at [973cb961198890449e0a80b4be4065dccff0abc0](https://github.com/DyadStablecoin/contracts/commit/973cb961198890449e0a80b4be4065dccff0abc0) and at [761e069](https://github.com/DyadStablecoin/contracts/commit/761e069) (`fix init`), and `src/staking/DyadXPv2.sol` is not on `main`. The implementation behind proxy `0xeF443646E52d1C28bd757F570D18F4Db30dB70F4`, `DyadXPv2` at `0x3305f9f47b783676dbaa2ecdfe8f4d307fee15ef`, still loops the supply and only `continue`s when `id2asset(i) == 0`, so the external read is still once per note. The patch does not copy that initializer. `syncNote` copies `lastXP` into `totalXP` the same way the old loop did. No new storage, and no caller denylist.

**Verified with Foundry.** The patched copy is [patch/src/test/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g.sol](patch/src/test/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g.sol). [test/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g_patch.sol](test/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g_patch.sol) runs the same `Exploit` against it.

```bash
cd 41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 88-note sample 4,528,777 gas, per note 51,463, extrapolated 45,390,366 > 30,000,000 |
| `test_fullSupply882_realCostExceedsBlockLimit` (control, original code) | PASS: real 882-note `initialize` uses 45,091,172 gas |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not a DoS: full-supply init fits inside a block`; sample window 25,857 gas, extrapolated 258,426; 882-note `initialize` 25,857 gas; notes 0 and 881 stay empty |
| `test_patched_syncNoteSnapshotsOneNote` (functionality) | PASS: `initialize` from the test uses 44,782 gas at 882 notes; `syncNote(7)` stores `lastAction` = block timestamp, `keroseneDeposited` = 1e18+7, `lastXP` = 0, `totalXP` = 0, `dyadMinted` = 5e17+7; note 8 stays empty; a second `initialize` reverts `already initialized`; `syncNote(882)` reverts `id out of range`; `syncNote` before `initialize` reverts `not initialized` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on `initialized = true`, where `initialize` returns without walking `dnftSupply`.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g_exp
forge test -vvv
# Fully local — no fork, no RPC, anvil_state.json is a stub.
# Expected: 3 tests PASS:
#   test_exploit()                      (882 notes -> initialize() burns ~45M gas > 30M block limit)
#   test_smallSupply_initializesFine()  (control: 50 notes -> ~2.6M gas, fits a block)
#   test_initialize_isOneShot()         (initialize is one-shot; brick has no re-call workaround)
```

PoC source: [test/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g_exp.sol](test/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g_exp.sol)
— drives the synthetic
[test/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g.sol](test/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g.sol),
which preserves the verbatim offending loop.

## Impact

The harm is a **permanent liveness brick**, not a fund theft:

- `DyadXPv2.initialize()` cannot be executed on-chain, so the DyadXPv2 upgrade can
  **never be activated**. The XP-staking module the upgrade introduces is dead on
  arrival.
- There is **no recovery path**: the cost scales with the DNFT supply, which only
  grows, so waiting makes it strictly worse. Any state or accounting the team intended
  to seed via that initializer (per-note `lastXP`/`totalXP`/`keroseneDeposited`/
  `dyadMinted`) can never be seeded through this code path.
- Whoever relies on the upgraded module — every DNFT/Kerosene staker expecting XP
  accrual under DyadXPv2 — is denied the feature entirely.

## Sources

- **AuditVault finding:** https://github.com/Auditware/AuditVault/blob/main/findings/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g.md
- **Original report (Pashov Audit Group — DYAD):** https://github.com/pashov/audits/blob/master/team/md/Dyad-security-review.md

---

*Reference: finding **[H-04] #41691** in the [Pashov Audit Group DYAD security review](https://github.com/pashov/audits/blob/master/team/md/Dyad-security-review.md) · curated by [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g.md)*
