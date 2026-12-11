# Taiko — Validity and contest bonds can be incorrectly burned for the correct and ultimately verified transition

> **Vulnerability classes:** vuln/loss-of-funds/frozen-funds · vuln/logic/state-overwrite · vuln/accounting/reward-refund

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/31930-h-02-validity-and-contests-bond-ca-be-incorrectly-burned-for.sol](test/31930-h-02-validity-and-contests-bond-ca-be-incorrectly-burned-for.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31930-h-02-validity-and-contests-bond-ca-be-incorrectly-burned-for.md -->
<!-- date: 2024-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — an honest prover's validity bond is permanently locked in the protocol even though the transition they proved is the one that is ultimately verified correct |
| **Protocol** | [Taiko](https://taiko.xyz) — a based, Ethereum-equivalent ZK-rollup, where block proposers/provers post bonds that back the correctness of the transitions they submit |
| **Vulnerable code** | `LibProving.sol` — the transition-state overwrite (`_ts.validityBond = _tier.validityBond; ... _ts.prover = msg.sender;`); `LibVerifying.sol` — `tko.transfer(ts.prover, bondToReturn)` pays out only the CURRENT record holder |
| **Bug class** | Unconditional state overwrite that drops the previous actor's claim to an already-escrowed bond; payout keyed to "current record" instead of "who was actually correct" |
| **Finding** | Code4rena — Taiko, 2024-03 · #31930 · reporter **monrel** |
| **Report** | [code4rena.com/reports/2024-03-taiko](https://code4rena.com/reports/2024-03-taiko) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/31930-h-02-validity-and-contests-bond-ca-be-incorrectly-burned-for.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain). Taiko acknowledged the behavior ("known... by design") but the judge kept it **High** because there is a direct, permanent loss of funds. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps
the two blamed overwrite/payout lines verbatim (adapted to a single-parent
reduction of Taiko's per-block `TransitionState`), so the frozen-bond outcome
becomes a measurable, asserted TKO balance.

---

## TL;DR

1. Taiko's `TransitionState` for a block records one prover, one tier and one
   `validityBond` — whoever most recently proved (or re-proved / overrode) the
   transition.
2. `LibProving`'s prove path **unconditionally overwrites** that record with
   the newest prover's data, on every call — there is no bookkeeping that
   preserves the PREVIOUS prover's bond claim.
3. `LibVerifying.verifyBlock` refunds the validity bond to whichever address
   is **CURRENTLY** on record when the block is finalized — never to the
   prover whose transition is the one *actually* being verified, if the
   record was overwritten in between.
4. In the report's example: Bob proves the correct transition T1 for parent
   P1 and posts a 1000 TKO bond. Later a Guardian re-proves the SAME parent
   (confirming T1 was correct all along). The overwrite wipes Bob's record;
   verification then pays out based on the Guardian's (zero) bond, not Bob's.
5. **Bob's 1000 TKO validity bond is never refunded to anyone — it is
   permanently locked inside the contract — even though his T1 is the
   transition that ends up verified.**

---

## The vulnerable code

The unconditional transition-state overwrite (verbatim, `LibProving.sol`
L387-392):

```solidity
_ts.validityBond = _tier.validityBond; // @> discards the PREVIOUS prover's bond claim
_ts.contestBond = 1;
_ts.contester = address(0);
_ts.prover = msg.sender;               // @> record now points at the newest prover only
_ts.tier = _proof.tier;
```

The guardian override path that only ever restores the *liveness* bond, never
the validity/contest bonds (verbatim, `LibProving.sol` L189-199):

```solidity
if (isTopTier) {
    bool returnLivenessBond = blk.livenessBond > 0 && _proof.data.length == 32
        && bytes32(_proof.data) == RETURN_LIVENESS_BOND;
    if (returnLivenessBond) {
        tko.transfer(blk.assignedProver, blk.livenessBond);
        blk.livenessBond = 0;
    }
}
```

Verification pays out whoever is **currently** on record (verbatim,
`LibVerifying.sol` L178-189):

```solidity
uint256 bondToReturn = uint256(ts.validityBond) + blk.livenessBond;
if (ts.prover != blk.assignedProver) {
    bondToReturn -= blk.livenessBond >> 1;
}
IERC20 tko = IERC20(_resolver.resolve("taiko_token", false));
tko.transfer(ts.prover, bondToReturn); // @> pays the CURRENT `ts.prover`, not the historically-correct one
```

## Root cause

The protocol tracks exactly one `(prover, validityBond, tier)` triple per
transition slot, and every prove/re-prove call replaces it wholesale. Nothing
records *who proved the transition that is actually correct* independent of
*who is currently on record*. Since verification only ever consults the
current record, any intervening override (contest, higher-tier proof, or a
guardian re-confirmation) permanently severs the original prover's claim to
their own bond — even when their original proof turns out to have been right
all along.

## Preconditions

- A transition for a given parent block is proved, contested, or re-proved
  more than once before the block is verified (a normal occurrence whenever a
  higher-tier prover or a guardian steps in).
- The final on-record prover differs from the prover whose transition is the
  one that ends up verified.

## Attack walkthrough

From [output.txt](output.txt):

1. Bob proves the correct transition T1 for parent block P1, posting his 1000
   TKO validity bond. The transition record now shows `(prover=Bob,
   validityBond=1000 TKO)`.
2. A Guardian later re-proves the SAME parent P1 — in the report's own
   example, this happens after an intervening contest/higher-tier proof, but
   the mechanism is the same regardless of how many hops occur in between:
   whichever prove call runs LAST wins the record. The overwrite sets
   `(prover=Guardian, validityBond=0)`, discarding Bob's 1000 TKO claim.
3. The block is verified. `verifyBlock` pays out `ts.validityBond +
   livenessBond` to `ts.prover` — the Guardian — using the record's current
   (zero) validity bond. Bob's 1000 TKO never left the contract's balance in
   this payout.
4. **HARM:** Bob's 1000 TKO validity bond is never refunded to him, the
   Guardian, or anyone — it is **permanently frozen** inside the contract,
   even though Bob's own T1 is the transition that was ultimately proven
   correct and verified.

A control test (`test_control_noOverride_bobIsRefundedCorrectly`) confirms
that when nobody overwrites Bob's record before verification, Bob is refunded
his bond exactly as expected — the bug requires an intervening re-prove of the
same parent by a different address.

## Diagrams

```mermaid
flowchart TD
    A["Bob proves correct transition T1 for parent P1"] --> B["Bob posts 1000 TKO validity bond"]
    B --> C["TransitionState: prover = Bob, validityBond = 1000 TKO"]
    C --> D["Guardian re-proves the SAME parent P1"]
    D --> E["VULN: overwrite -- prover = Guardian, validityBond = 0"]
    E --> F["Bob's claim to his 1000 TKO is discarded"]
    F --> G["Block is verified"]
    G --> H["verifyBlock pays ts.validityBond + livenessBond to ts.prover"]
    H --> I["Guardian receives only the liveness bond"]
    I --> J["Bob's 1000 TKO stays PERMANENTLY LOCKED in the contract"]
```

```mermaid
sequenceDiagram
    participant Bob as Bob (honest prover)
    participant L1 as TaikoL1
    participant G as Guardian

    Bob->>L1: proveBlock(P1, tierSGX, 1000 TKO)
    L1->>L1: transitions[P1] = (prover: Bob, validityBond: 1000 TKO)
    Note over L1: T1 is in fact the correct transition
    G->>L1: proveBlock(P1, tierGuardian, 0 TKO)
    L1->>L1: transitions[P1] = (prover: Guardian, validityBond: 0)  #59 VULN: Bob's record erased
    Note over L1: Bob's claim to his own bond is gone
    Bob->>L1: verifyBlock(P1)
    L1->>G: transfer(livenessBond)
    Note over L1,Bob: Bob's 1000 TKO never leaves the contract
```

## Impact

- Any prover whose correct transition is subsequently re-proved by another
  address (contest, higher tier, or guardian override) permanently loses
  their validity bond, regardless of whether their original proof was
  correct.
- The funds are not merely misdirected to the wrong party — they become
  **unrecoverable dead weight** locked inside the protocol, since nothing
  tracks the original prover's claim once the record is overwritten.
- This directly disincentivizes honest, fast proving: a prover who is later
  "confirmed correct" by a guardian still loses their bond, undermining the
  bond-based security model the protocol relies on.

## Fix

**Let the guardian's proof pay back the validity bond of the prover it confirms.** When a
guardian (top-tier) proof re-proves a parent that already has a prover on record,
`TaikoL1.proveBlock()` now transfers that prover's `validityBond` back to them before the record
is overwritten. One internal constant (`TIER_GUARDIAN`) is added; the storage layout, the
external interface and `verifyBlock()` are unchanged.

```diff
     MockTko public tko;
     uint96 public constant LIVENESS_BOND = 1 ether;
+    uint16 internal constant TIER_GUARDIAN = 1000; // top tier (as in the Exploit)
 
         // New prover posts their tier's validity bond.
         tko.transferFrom(msg.sender, address(this), tierValidityBond);
 
-        // @> VULN (LibProving.sol L387-392): the transition record is
-        // overwritten UNCONDITIONALLY with the new prover/tier/bond. Whatever
-        // validityBond amount the PREVIOUS prover posted is simply dropped
-        // from `_ts` here — it stays locked in this contract's balance with
-        // no mapping back to the previous prover, even though their proof
-        // might be the one that is ultimately verified correct later.
+        // FIX (C4 2024-03-taiko #266): a guardian (top-tier) proof of this
+        // parent confirms the transition already on record, so the guardian
+        // path pays the recorded prover's validity bond back before the record
+        // is overwritten, instead of silently dropping that prover's claim.
+        if (tier == TIER_GUARDIAN && _ts.prover != address(0)) {
+            tko.transfer(_ts.prover, _ts.validityBond);
+        }
         _ts.validityBond = tierValidityBond;
         _ts.contestBond = 1;
         _ts.contester = address(0);
         _ts.prover = msg.sender;
         _ts.tier = tier;
-        // FIX: before overwriting, if the transition hash is unchanged (i.e. a
-        // guardian is merely re-confirming the SAME transition rather than
-        // proving a genuinely different one), refund the previous prover's
-        // validityBond to the previous prover instead of discarding the claim.
     }
```

**Why it stops the exploit.** The bond was lost at the guardian's re-prove: the overwrite set
the record to `(prover = Guardian, validityBond = 0)` and nothing remembered Bob's 1000 TKO. With
the fix, that same guardian call first sends the recorded 1000 TKO back to Bob, and only then
writes the guardian into the record. `verifyBlock()` then pays the guardian the 1 TKO liveness
bond, Bob holds his 1000 TKO again and TaikoL1 ends with 0. The PoC's `run()` requires Bob's
balance to be 0 at the end, so on the patched code it reverts with
`harm: bob permanently lost his validity bond`.

**Provenance.** The fix follows the recommendation of the Code4rena finding
([2024-03-taiko #266](https://github.com/code-423n4/2024-03-taiko-findings/issues/266)): let the
guardian pay back validity and contest bonds in the same way it already pays back liveness bonds.
Taiko acknowledged the issue and said the behaviour is by design, with the Taiko Foundation
compensating affected provers off-protocol; the issue links no in-protocol fix. In the
recommendation the guardian names the bonds to refund in `_proof.data`. This reduction keeps one
transition per parent and its `proveBlock()` takes no proof data, so the guardian's re-prove is
itself the confirmation of the transition on record, and the patch refunds the recorded prover on
a guardian proof. A non-guardian override still replaces the record as before (in the real
protocol that is the path where a wrong transition is slashed). The recommendation's second part,
not paying the overridden bond to the guardian as a reward in `_overrideWithHigherProof()`, has
no counterpart here because the reduction pays no override rewards.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31930-h-02-validity-and-contests-bond-ca-be-incorrectly-burned-for.sol](patch/src/test/31930-h-02-validity-and-contests-bond-ca-be-incorrectly-burned-for.sol);
[test/31930-h-02-validity-and-contests-bond-ca-be-incorrectly-burned-for_patch.sol](test/31930-h-02-validity-and-contests-bond-ca-be-incorrectly-burned-for_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_bobLosesValidityBond_forTheCorrectTransition` (control, original code) | PASS: Bob ends with 0 TKO, the guardian with 1 TKO, 1000 TKO frozen in TaikoL1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `harm: bob permanently lost his validity bond`; the same three steps driven directly leave Bob with 1000 TKO, the guardian with 1 TKO and TaikoL1 with 0 |
| `test_patched_soloProveAndVerifyRefundsProver` (functionality) | PASS: a single proof and verification still refunds the 1000 TKO bond plus the 1 TKO liveness bond |
| `test_patched_nonGuardianOverrideUnchanged` (functionality) | PASS: a tier-200 override by another prover still replaces the record and is paid its 2000 TKO bond plus the liveness bond |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed TaikoL1. "Go to the fix" stops on the transfer that returns Bob's
1000 TKO during the guardian's re-prove.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/31930-h-02-validity-and-contests-bond-ca-be-incorrectly-burned-for.md
- Original report: https://code4rena.com/reports/2024-03-taiko
- Reduced-source provenance: blamed lines quoted directly from the AuditVault
  finding, which cites `github.com/code-423n4/2024-03-taiko` commit
  `f58384f44dbf4c6535264a472322322705133b11`,
  `packages/protocol/contracts/L1/libs/LibProving.sol` (L189-199, L387-392)
  and `packages/protocol/contracts/L1/libs/LibVerifying.sol` (L178-189).

## Taxonomy (AuditVault)

- **genome:** frozen-funds, direct-drain, reward-accounting, timestamp-dependence
- **sector:** staking, zk
- **severity:** high
