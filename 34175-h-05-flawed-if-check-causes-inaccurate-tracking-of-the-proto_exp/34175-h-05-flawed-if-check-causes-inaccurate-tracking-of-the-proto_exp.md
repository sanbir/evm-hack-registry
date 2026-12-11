# DittoETH — flawed `&&` check corrupts protocol-wide collateral/debt accounting

> **Vulnerability classes:** vuln/logic/wrong-boolean-operator · vuln/accounting/invariant-break · vuln/access-control/insufficient-guard

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto_exp.sol](test/34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto.md -->
<!-- date: 2024-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a shorter can claim collateral from a Short Record whose redeemer's dispute window hasn't elapsed; a subsequent, entirely honest dispute then permanently corrupts the protocol's asset-level `ercDebt`/collateral totals |
| **Protocol** | [DittoETH](https://ditto.eth.limo) — decentralized synthetic-asset exchange (redemption mechanism) |
| **Vulnerable code** | `RedemptionFacet.claimRemainingCollateral` — the `&&` ownership/id check |
| **Bug class** | Wrong boolean operator (`&&` instead of `||`) that silently drops one half of a two-part authorization check |
| **Finding** | code4rena — 2024-03-dittoeth · [H-05] · reporter **Samuraii77** |
| **Report** | [code4rena.com/reports/2024-03-dittoeth](https://code4rena.com/reports/2024-03-dittoeth) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto.md) |
| **Status** | Audit finding — caught in review, confirmed by the DittoETH team (not exploited on-chain). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The real
`RedemptionFacet` uses SSTORE2-packed proposal slates across `proposeRedemption`,
`claimRemainingCollateral`, and `disputeRedemption`; the PoC keeps the exact blamed
`&&` check (`@> VULN`) verbatim and faithfully reduces the propose/claim/dispute
bookkeeping so the resulting accounting corruption is directly measurable.

---

## TL;DR

1. `claimRemainingCollateral(redeemer, claimIndex, id)` lets a shorter reclaim a
   fully-redeemed Short Record's leftover collateral, but only after the NAMED
   redeemer's dispute window has elapsed.
2. It's supposed to check BOTH that `msg.sender` is the redeemed shorter AND that
   `id` matches the redeemer's own proposal (`claimProposal.shortId`).
3. It uses `&&` instead of `||`, so whenever `msg.sender == claimProposal.shorter`
   the whole check evaluates to `false` — `id` is **never actually validated**.
4. A shorter can therefore name a redeemer whose window has elapsed while passing
   the `id` of a **completely different** Short Record, closing that one early —
   even if its own redeemer's dispute window is still wide open.
5. Later, an entirely honest dispute of that still-open proposal blindly restores
   collateral/debt onto the now-closed Short Record and re-credits the same amounts
   into the protocol's asset-level totals — permanently breaking the
   "asset totals == sum of active Short Records" invariant.

---

## The vulnerable code

From `RedemptionFacet.sol#L361` (audited commit `91faf46`):

```solidity
        MTypes.ProposalData memory claimProposal = decodedProposalData[claimIndex];

❌      if (claimProposal.shorter != msg.sender && claimProposal.shortId != id) revert Errors.CanOnlyClaimYourShort();
```

`&&` means the revert only fires when BOTH sub-conditions are true. If
`msg.sender == claimProposal.shorter` (the common, honest-looking case — the caller
really is a shorter with a redeemed Short Record somewhere), the first sub-condition
is already `false`, so the AND short-circuits to `false` and the whole check never
reverts — **regardless of what `id` is**. `id` is the argument that's supposed to
tie the claim to `claimProposal.shortId`; with `&&`, that tie is fiction.

The PoC's `Vulnerable` contract preserves this exact check as `@> VULN`, along with
a faithful reduction of `proposeRedemption` (RedemptionFacet.sol#L152,
`Asset.ercDebt -= p.totalAmountProposed`) and `disputeRedemption`
(RedemptionFacet.sol#L263-L276, which restores collateral/ercDebt onto every Short
Record in the disputed slate and re-credits the asset-level totals).

---

## Root cause

Two independent facts need to be true for a legitimate early claim: (1) the caller
owns the redeemed Short Record, and (2) the `id` argument names THAT redeemer's
actual proposal. The code conflates them with `&&`, which only enforces "at least
one holds" is false to trigger a revert — but since fact (1) is almost always true
for a legitimate-looking caller, fact (2) is effectively unchecked.

## Preconditions

- A shorter has (at least) two Short Records, redeemed by two different redeemers
  whose dispute windows end at different times.
- One redeemer's window has already elapsed; another's has not.

No special privilege is required — any shorter with two in-flight redemptions can
trigger this, and the subsequent corruption only needs an ordinary, honest disputer
acting on the still-open proposal.

## Attack walkthrough

1. Redeemer proposes redemption of SR#1 (owned by Shorter). Its dispute window is
   short and elapses almost immediately.
2. Redeemer2 proposes redemption of SR#2 (also owned by Shorter), with a
   dispute window that stays open far longer.
3. Shorter calls `claimRemainingCollateral(redeemer, claimIndex=0, id=SR#2's id)` —
   naming Redeemer (whose window elapsed) but passing SR#2's id (whose OWN
   redeemer's window has not elapsed). The flawed `&&` check lets this through:
   SR#2 is closed and its collateral paid out, before it should have been claimable.
4. A disputer, with no knowledge of step 3, legitimately disputes Redeemer2's
   proposal (correctly proving a lower-CR Short Record should have been included
   instead). `disputeRedemption` iterates the ENTIRE disputed slate and restores
   collateral/ercDebt onto every named Short Record — including SR#2, which is
   already closed — and re-credits the protocol's asset-level totals by the same
   amounts.
5. SR#2's fields now hold nonzero collateral/debt again, but its status stays
   `Closed` (excluded from any sum over active Short Records), while the
   asset-level totals were bumped as though SR#2 were still active. The mismatch is
   permanent — there is no path that reconciles it after the fact.

---

## Diagrams

```mermaid
sequenceDiagram
    participant Shorter
    participant Redemption as RedemptionFacet
    participant SR2 as Short Record #2
    participant Disputer

    Note over Redemption: Redeemer's window elapsed#59;#10;Redeemer2's window still open (SR2)

    Shorter->>Redemption: claimRemainingCollateral(redeemer, 0, id#61;SR2)
    Note over Redemption: VULN: `&&` never checks id against redeemer's own proposal
    Redemption->>SR2: pay out collateral, status #61; Closed
    Note over SR2: collateral FIELD left stale#10;(never zeroed)

    Disputer->>Redemption: disputeRedemption(redeemer2, 0)
    Redemption->>SR2: collateral += colRedeemed#10;ercDebt += ercDebtRedeemed
    Redemption->>Redemption: assetCollateral += colRedeemed#10;assetErcDebt += ercDebtRedeemed

    Note over SR2,Redemption: SR2 stays Closed (excluded from active sum)#10;but asset totals were bumped as if active#10;-#62; permanent accounting mismatch
```

---

## Impact

- **Accounting corruption (permanent)**: the protocol's asset-level `ercDebt` and
  collateral totals no longer equal the sum across active Short Records — every
  downstream calculation that relies on these totals (fee rates, redemption
  eligibility, solvency checks) now operates on wrong numbers, with no way to
  reconcile after the fact.
- **Broken dispute-window guarantee**: a redeemer's dispute window can be bypassed
  by aiming a claim at a DIFFERENT Short Record than the one actually eligible.

## Remediation

```diff
-        if (claimProposal.shorter != msg.sender && claimProposal.shortId != id) revert Errors.CanOnlyClaimYourShort();
+        if (claimProposal.shorter != msg.sender || claimProposal.shortId != id) revert Errors.CanOnlyClaimYourShort();
```

## Fix

**Require both the shorter and the Short Record id to match the claimed proposal.** The check in
`claimRemainingCollateral` uses `||` instead of `&&`, so it reverts with `CanOnlyClaimYourShort`
when the caller is not the proposal's shorter **or** `id` is not the proposal's `shortId`. This
is the check DittoETH ships in its next audited codebase
([`ClaimRedemptionFacet.sol#L71`](https://github.com/code-423n4/2024-07-dittoeth/blob/main/contracts/facets/ClaimRedemptionFacet.sol#L71)).
Only the operator changes (plus the comment block around it); the storage layout, the interface
and `disputeRedemption` are as before.

```diff
-        // ============ VULNERABLE CHECK (verbatim, RedemptionFacet.sol#L361) ============
-        if (claimProposal.shorter != msg.sender && claimProposal.shortId != id) revert CanOnlyClaimYourShort();
-        // @> VULN: `&&` instead of `||`. `id` is supposed to be cross-checked against
-        //          claimProposal.shortId, but the `&&` short-circuits to `false`
-        //          (no revert) whenever msg.sender == claimProposal.shorter — so `id`
-        //          can name a COMPLETELY DIFFERENT Short Record than the one this
-        //          redeemer's proposal is actually about.
-        // FIX: if (claimProposal.shorter != msg.sender || claimProposal.shortId != id) revert ...;
+        // ============ FIXED CHECK (DittoETH ClaimRedemptionFacet, `||`) ============
+        if (claimProposal.shorter != msg.sender || claimProposal.shortId != id) revert CanOnlyClaimYourShort();
+        // FIX: `||` instead of `&&`. The claim now reverts unless BOTH the caller is the
+        //      shorter of this proposal AND `id` is that proposal's shortId, so `id` can
+        //      only name the Short Record whose redeemer's dispute window has elapsed.
+        //      A Short Record from another redeemer's still-open proposal can no longer
+        //      be closed early, so a later honest dispute never credits the asset totals
+        //      for a Short Record that is already Closed.
         // ================================================================================
 
         _claimRemainingCollateral(msg.sender, id);
```

**Why it stops the exploit.** The attack is `claimRemainingCollateral(redeemer, 0, 2)`: redeemer's
dispute window has elapsed, but redeemer's proposal is about SR#1, and id 2 is SR#2 from
redeemer2's still-open proposal. With `||` the id mismatch alone reverts the call with
`CanOnlyClaimYourShort`, and the whole run is rolled back. Replaying the same sequence step by
step: SR#2 stays open (`FullyFilled`, 10 ETH collateral), no collateral is paid out (asset
collateral stays 70 ETH), and the honest dispute of redeemer2's proposal restores an active
Short Record, so the asset totals (80 ETH collateral, 13000 ercDebt) equal the sum of active
Short Records instead of overshooting by 10 ETH / 5000 ercDebt.

**Provenance.** The Code4rena report's recommended mitigation is `||` instead of `&&`; DittoETH
confirmed the finding. In the codebase DittoETH brought to the July 2024 Code4rena audit,
`RedemptionFacet` is split into separate facets and `ClaimRedemptionFacet.claimRemainingCollateral`
has exactly this `||` check. The patch applies it to the PoC's reduced contract.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto.sol](patch/src/test/34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto.sol);
[test/34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto_patch.sol](test/34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_flawedCheckCorruptsProtocolAccounting` (control, original code) | PASS: asset collateral overshoots the active sum by 10 ETH, ercDebt by 5000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `CanOnlyClaimYourShort`; step-by-step replay keeps SR#2 open, and after the dispute asset totals (80 ETH / 13000) equal the active sum |
| `test_patched_claimWithMatchingIdStillWorks` (functionality) | PASS: SR#1 claimed with its own id (collateral 70 → 60 ETH); SR#2 blocked until redeemer2's window elapses, then claimed (50 ETH / 8000 left); a non-shorter caller is rejected; totals match the active sum throughout |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the `||` check that now reverts
the claim of SR#2.

## How to reproduce

```bash
export PATH="$HOME/.foundry/bin:$PATH"
cd 34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto_exp
forge test -vvv
```

Both tests pass: the main PoC runs the full propose → premature-claim → honest-dispute
sequence and asserts the exact numeric mismatch (`assetCollateral` overshoots by SR#2's
resurrected 10 ether; `assetErcDebt` overshoots by SR#2's resurrected 5000 ether). The
control test shows that when the claimed `id` genuinely matches the named redeemer's
proposal, no corruption is possible — isolating the bug to the flawed `&&`.

---

## Sources

- AuditVault finding: [34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto.md](https://github.com/Auditware/AuditVault/blob/main/findings/34175-h-05-flawed-if-check-causes-inaccurate-tracking-of-the-proto.md)
- Original report: [code4rena.com/reports/2024-03-dittoeth](https://code4rena.com/reports/2024-03-dittoeth) — [H-05]
- Reduced source: [github.com/code-423n4/2024-03-dittoeth](https://github.com/code-423n4/2024-03-dittoeth) @ `91faf46078bb6fe8ce9f55bcb717e5d2d302d22e` — `contracts/facets/RedemptionFacet.sol#L152,L263-L276,L347-L364`, `contracts/libraries/AppStorage.sol#L92`

**Taxonomy (AuditVault):** `genome/wrong-condition` · `genome/data-corruption/price-manipulation` · `genome/access-roles` · `genome/liquidation-underwater` · `genome/oracle-freshness` · `sector/governance` · `sector/lending` · `severity/high`
