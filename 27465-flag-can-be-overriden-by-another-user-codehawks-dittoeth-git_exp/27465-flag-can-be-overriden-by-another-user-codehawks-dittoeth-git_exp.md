# DittoETH — Flag can be overridden by another user

> **Vulnerability classes:** vuln/logic/wrong-threshold · vuln/loss-of-funds/reward-theft · vuln/access-control/shared-resource

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git_exp.sol](test/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git.md -->
<!-- date: 2023-09 -->

---

## Key info

| | |
|---|---|
| **Impact** | **MEDIUM/HIGH** (report severity Medium; AuditVault severity tag High) — a new flagger can hijack another flagger's global flaggerId slot via a completely UNRELATED short, stealing their liquidation reward eligibility one liquidation-tier too early |
| **Protocol** | [DittoETH](https://github.com/Cyfrin/2023-09-ditto) — order-book perpetual-style protocol (Codehawks, 2023-09) |
| **Vulnerable code** | `LibShortRecord::setFlagger` (`contracts/libraries/LibShortRecord.sol`) |
| **Bug class** | Wrong threshold: compares elapsed time against `firstLiquidationTime` where `secondLiquidationTime` is required |
| **Finding** | serialcoder (Codehawks), 2023-09 · #27465 |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) — real DittoETH targets `0.8.21` |
| **Repo (context)** | [Cyfrin/2023-09-ditto](https://github.com/Cyfrin/2023-09-ditto) @ `598e4b1` |

This is an **audit finding**, not a historical on-chain incident. The Playground
runs a fully LOCAL synthetic: the vulnerable `setFlagger` id-reuse time check
is inlined verbatim, reduced to a minimal flagger/liquidation-reward model.

---

## TL;DR

1. A `flaggerId` is a **global, reusable slot** (`flagMapping[id] => address`
   tracks who currently holds it); each `ShortRecord` just stores WHICH
   `flaggerId` number flags it.
2. `setFlagger` lets a brand-new flagger reuse an existing `flaggerId` slot
   once `firstLiquidationTime` hours have passed since **that slot's
   holder's own last update**.
3. But the original flagger is supposed to keep **exclusive** liquidation
   rights on the short **they** flagged until the LATER
   `secondLiquidationTime` — the check uses the wrong (earlier) threshold.
4. Because the slot is global, hijacking it via a **completely unrelated
   short's** flag call silently reassigns liquidation-reward eligibility for
   the ORIGINAL flagger's short too — one liquidation-tier too early.
5. Result: the original flagger loses the ability to liquidate their own
   flagged short, and the hijacker — who never touched that short — collects
   its liquidation reward instead.

---

## The vulnerable code

The wrong-threshold check (verbatim, `LibShortRecord::setFlagger`):

```solidity
function setFlagger(STypes.ShortRecord storage short, address cusd, uint16 flaggerHint) internal {
    if (flagStorage.g_flaggerId == 0) {
        address flaggerToReplace = s.flagMapping[flaggerHint];
        uint256 timeDiff = flaggerToReplace != address(0)
            ? LibOrders.getOffsetTimeHours() - s.assetUser[cusd][flaggerToReplace].g_updatedAt
            : 0;
        //@dev re-use an inactive flaggerId
        if (timeDiff > LibAsset.firstLiquidationTime(cusd)) {   // <- should be secondLiquidationTime
            delete s.assetUser[cusd][flaggerToReplace].g_flaggerId;
            short.flaggerId = flagStorage.g_flaggerId = flaggerHint;
        } else if (s.flaggerIdCounter < type(uint16).max) {
            ...
        }
        s.flagMapping[short.flaggerId] = msg.sender;
```

This reduction keeps the exact wrong-threshold comparison, marked `@> VULN`
below, and mirrors the global `flagMapping` slot semantics.

---

## Root cause

DittoETH's liquidation flow has two time tiers: the flagger who flags a
short gets an **exclusive** window (`firstLiquidationTime` → `secondLiquidationTime`)
to liquidate it themselves and collect the reward; only after
`secondLiquidationTime` should the flaggerId slot become available for
reuse by anyone else. `setFlagger`'s id-reuse branch checks the **wrong**
(earlier) threshold — `firstLiquidationTime` — so the exclusive window is
cut short by exactly the gap between the two thresholds, and the reuse can
be triggered from **any** short's flag call, not just the one whose slot is
being reused.

## Preconditions

- Flagger1 has flagged Short1, receiving a freshly-minted `flaggerId`.
- At least `firstLiquidationTime` hours have passed since Flagger1's last
  update (but possibly still well before `secondLiquidationTime`).
- Flagger2 has never held a `flaggerId` slot themselves and flags ANY other
  short, passing Flagger1's `flaggerId` as the reuse hint.

## Attack walkthrough

From [output.txt](output.txt):

1. Flagger1 flags **Short1** first, receiving a freshly-minted `flaggerId`.
2. **15 hours** pass — past `FIRST_LIQUIDATION_TIME` (10) but well before
   `SECOND_LIQUIDATION_TIME` (20). Flagger1's exclusive window on Short1
   should still be running.
3. Flagger2, who has never flagged anything, flags a completely **unrelated
   Short2**, passing Flagger1's `flaggerId` as the hint.
4. **VULN:** the buggy time check (`timeDiff > FIRST_LIQUIDATION_TIME`)
   passes. Flagger1's `flaggerId` slot is deleted and reassigned to
   Flagger2 — via a short Flagger2 never touched.
5. **HARM:** Flagger1 can no longer liquidate his OWN flagged short — his
   `liquidate(Short1)` call now reverts (`MarginCallIneligibleWindow`).
6. **HARM:** Flagger2 CAN liquidate Short1 and collects its **100-unit**
   liquidation reward, despite never having flagged Short1 at all.

A control test confirms that, before `FIRST_LIQUIDATION_TIME` has elapsed,
the reuse attempt correctly falls through to minting a fresh `flaggerId`
instead of hijacking the existing slot — proving the bug is specifically the
wrong threshold, not that the reuse guard is missing entirely.

## Diagrams

```mermaid
flowchart TD
    A[Flagger1 flags Short1 - gets flaggerId slot] --> B[15 hours pass]
    B --> C["Flagger2 flags UNRELATED Short2, hint = Flagger1's flaggerId"]
    C --> D{"timeDiff > FIRST_LIQUIDATION_TIME (10)?"}
    D -- "Yes: wrong threshold, should be SECOND (20)" --> E[Flagger1's slot deleted, reassigned to Flagger2]
    E --> F[Flagger1 can no longer liquidate Short1]
    E --> G[Flagger2 liquidates Short1, steals its 100-unit reward]
```

```mermaid
sequenceDiagram
    participant F1 as Flagger1
    participant F2 as Flagger2
    participant MGR as MarginCallManager
    F1->>MGR: flagShort(Short1, hint=0)
    Note over MGR: Short1.flaggerId = 1#59; flagMapping[1] = F1
    Note over MGR: 15 hours pass
    F2->>MGR: flagShort(Short2, hint=1)
    Note over MGR: timeDiff(15) > FIRST_LIQUIDATION_TIME(10) -- WRONG threshold
    Note over MGR: flagMapping[1] = F2 (hijacked)
    F1->>MGR: liquidate(Short1)
    MGR-->>F1: reverts - MarginCallIneligibleWindow
    F2->>MGR: liquidate(Short1)
    MGR-->>F2: 100-unit reward (stolen)
```

## Remediation

Compare against `secondLiquidationTime`, per the finding's own recommendation:

```diff
-if (timeDiff > LibAsset.firstLiquidationTime(cusd)) {
+if (timeDiff > LibAsset.secondLiquidationTime(cusd)) {
     delete s.assetUser[cusd][flaggerToReplace].g_flaggerId;
     short.flaggerId = flagStorage.g_flaggerId = flaggerHint;
 } else if (s.flaggerIdCounter < type(uint16).max) {
```

## Fix

**Reuse a flaggerId only after the second liquidation time.** `flagShort` reuses an existing `flaggerId` only when the elapsed time is greater than `SECOND_LIQUIDATION_TIME` (20). That is the only change: the storage layout and the external functions stay as they are.

```diff
             // @dev re-use an inactive flaggerId
-            if (timeDiff > FIRST_LIQUIDATION_TIME) { // @> VULN: compares against FIRST_LIQUIDATION_TIME - should be SECOND_LIQUIDATION_TIME, the point at which the ORIGINAL flagger's exclusive window actually ends
+            if (timeDiff > SECOND_LIQUIDATION_TIME) { // FIX: reuse a flaggerId only after SECOND_LIQUIDATION_TIME, once the original flagger's exclusive window has ended
                 delete flagState[flaggerToReplace].g_flaggerId;
                 sr.flaggerId = flagStorage.g_flaggerId = flaggerHint;
             } else if (flaggerIdCounter < type(uint16).max) {
```

**Why it stops the exploit.** Flagger2 flags Short2 15 hours after Flagger1 flagged Short1, and passes Flagger1's id as the hint. 15 is not greater than 20, so Short1's slot stays with Flagger1 and Short2 is minted `flaggerId` 2. `Exploit.run()` requires the slot to belong to Flagger2 and reverts with `flaggerId slot was not hijacked`. The reward pool still holds 1000 units and Flagger2's balance is 0. The same calls, run again after that revert, pay Flagger1 the 100-unit reward; Flagger2's balance stays 0 and the pool is left at 900.

**Provenance.** serialcoder's CodeHawks recommendation (finding 27465, contest [clm871gl00001mp081mzjdlwc](https://www.codehawks.com/contests/clm871gl00001mp081mzjdlwc)) is to compare `timeDiff` with `LibAsset.secondLiquidationTime`. The contest tree still compares against `firstLiquidationTime` ([LibShortRecord.sol#L394](https://github.com/Cyfrin/2023-09-ditto/blob/598e4b1c9a95b2f52f57f40982c898a826539760/contracts/libraries/LibShortRecord.sol#L394)). The July 2024 contracts mark `flaggerIdCounter` and `flagMapping` unused ([AppStorage.sol#L16](https://github.com/code-423n4/2024-07-dittoeth/blob/ca3c5bf8e13d0df6a2c1f8a9c66ad95bbad35bce/contracts/libraries/AppStorage.sol#L16)), which retires the reusable slot. This patch keeps the slot and applies the recommended threshold.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git.sol](patch/src/test/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git.sol);
[test/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git_patch.sol](test/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git_patch.sol)
runs the same `Exploit` against it.

```bash
cd 27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_FlagCanBeOverriddenByAnotherUser` (control, original code) | PASS: Flagger2's reward is 100 and Flagger1's liquidation fails |
| `test_Control_BeforeThreshold_NoHijack` (control, original code) | PASS: at 5 hours Flagger1 still holds Short1's slot and liquidates it |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `flaggerId slot was not hijacked`; pool 1000 and Flagger2 balance 0; the replay pays Flagger1 100 and leaves the pool at 900 |
| `test_patched_exclusiveWindowThenReuse` (functionality) | PASS: at 20 hours Flagger1 still holds the slot and receives 100; at 21 hours `flaggerId` 1 is reused and Flagger3 receives 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `setFlagger`. "Go to the fix" stops on the comparison with `SECOND_LIQUIDATION_TIME`.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git_exp
forge test -vvv
# Fully local — no fork, no RPC, no anvil_state required.
# Expected: both tests PASS:
#   test_FlagCanBeOverriddenByAnotherUser   (attack: Flagger2 steals Short1's reward)
#   test_Control_BeforeThreshold_NoHijack   (control: below the threshold, no hijack occurs)
```

PoC source: [test/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git_exp.sol](test/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git_exp.sol)
— the verbatim vulnerable wrong-threshold comparison plus a minimal
flag/liquidate/reward scaffold and a control test.

> Note: real DittoETH computes `firstLiquidationTime`/`secondLiquidationTime`
> per-asset and ties liquidation rewards to actual margin-call payout math —
> out of scope here. This reduction keeps a single global flaggerId slot and
> the exact wrong-threshold comparison the finding blames, faithful to the
> finding's own quoted `setFlagger` snippet and PoC test
> (`test_FlaggerId_Override_Before_Call`).

---

*Reference: finding **#27465** by **serialcoder** (Codehawks, 2023-09) · [Cyfrin/2023-09-ditto](https://github.com/Cyfrin/2023-09-ditto) · curated by [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git.md)*
