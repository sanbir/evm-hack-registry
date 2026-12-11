# DittoETH — disputing a closed Short Record permanently locks its collateral

> **Vulnerability classes:** vuln/loss-of-funds/direct-drain · vuln/logic/missing-state-check · vuln/accounting/dead-credit

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t_exp.sol](test/34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t.md -->
<!-- date: 2024-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — if a Short Record referenced by a redemption proposal is closed (exit/liquidation/transfer) before the proposal is disputed, the dispute still credits it with collateral it can never pay out again — a direct, permanent fund loss |
| **Protocol** | [DittoETH](https://ditto.eth.limo) — decentralized synthetic-asset exchange (redemption mechanism) |
| **Vulnerable code** | `RedemptionFacet.disputeRedemption` — the collateral/ercDebt restoration loop |
| **Bug class** | Missing state check: a "give back" operation doesn't verify its target is still live before crediting it |
| **Finding** | code4rena — 2024-03-dittoeth · [H-06] · reporter **klau5** |
| **Report** | [code4rena.com/reports/2024-03-dittoeth](https://code4rena.com/reports/2024-03-dittoeth) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t.md) |
| **Status** | Audit finding — caught in review, confirmed by the DittoETH team (not exploited on-chain). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps the
blamed restoration lines (`@> VULN`) verbatim and reduces the propose/exit/dispute
flow to the minimum needed to force a Short Record closed while it is still
referenced by an undisputed proposal.

---

## TL;DR

1. A redemption proposal removes debt (and marks pending) collateral from a Short
   Record, but does **not** lock that Short Record against ordinary closure.
2. The shorter can still exit the Short Record normally at any time — nothing
   checks whether a live proposal references it.
3. If a disputer later (rightfully) disputes the proposal, `disputeRedemption`
   blindly restores collateral/ercDebt onto every Short Record in the proposal's
   slate — **without checking whether it's still open.**
4. If it was closed in the meantime, the credited collateral lands on a struct
   whose status is permanently `Closed` — no user-facing function will ever read
   or pay it out again.
5. The protocol's global collateral total is bumped by the same amount, so the
   protocol believes it holds funds that, in reality, are gone for good.

---

## The vulnerable code

From `RedemptionFacet.sol#L267-L268` (audited commit `91faf46`):

```solidity
            for (uint256 i = incorrectIndex; i < decodedProposalData.length; i++) {
                currentProposal = decodedProposalData[i];

                STypes.ShortRecord storage currentSR = s.shortRecords[d.asset][currentProposal.shorter][currentProposal.shortId];
❌              currentSR.collateral += currentProposal.colRedeemed;
❌              currentSR.ercDebt += currentProposal.ercDebtRedeemed;

                d.incorrectCollateral += currentProposal.colRedeemed;
                d.incorrectErcDebt += currentProposal.ercDebtRedeemed;
            }

            s.vault[Asset.vault].dethCollateral += d.incorrectCollateral;
            Asset.dethCollateral += d.incorrectCollateral;
            Asset.ercDebt += d.incorrectErcDebt;
```

`currentSR` is fetched fresh from storage and written to unconditionally — there is
no `if (currentSR.status != SR.Closed)` guard anywhere in this loop. The asset-level
`dethCollateral` (see `AppStorage.sol#L92`) is bumped by the same amount right
after, regardless of whether the credit actually landed somewhere live.

---

## Root cause

`disputeRedemption` assumes every Short Record named in a proposal's slate is still
the same live position it was when the proposal was created. Nothing in the
protocol prevents the shorter from closing it in the meantime through a completely
ordinary path (exit, being liquidated, or a transfer) — the proposal creates no
lock, hold, or reference-count on the Short Record it points at.

## Preconditions

- A redemption proposal references a Short Record.
- That Short Record is closed by any ordinary means before the proposal is
  disputed.
- Someone disputes the proposal (for any legitimate reason — the bug does not
  depend on how the dispute is won).

## Attack walkthrough

1. A redeemer proposes redemption that (wrongly) includes a shorter's Short
   Record, immediately removing part of its collateral/debt as pending
   redemption.
2. Independently of the proposal, the shorter performs an ordinary exit on the
   same Short Record. This is completely legitimate — nothing stops it. The
   Short Record's status becomes `Closed`.
3. A disputer later proves the proposal was wrong and disputes it. `disputeRedemption`
   iterates the entire slate and credits collateral/ercDebt back onto every
   referenced Short Record — including the one that is now `Closed`.
4. The Short Record's fields hold nonzero collateral again, but its status
   never leaves `Closed` — no further protocol function can ever act on it.
5. The protocol's global collateral counter was bumped by the same amount as if
   the credit were recoverable. It is not. The funds are gone.

---

## Diagrams

```mermaid
sequenceDiagram
    participant Redeemer
    participant Shorter
    participant Redemption as RedemptionFacet
    participant SR3 as Short Record #3
    participant Disputer

    Redeemer->>Redemption: proposeRedemption(includes SR3)
    Redemption->>SR3: collateral/ercDebt reduced (pending redemption)

    Shorter->>Redemption: exitShort(3) — ordinary, unrelated action
    Redemption->>SR3: status #61; Closed#10;(remaining collateral FIELD left stale)

    Disputer->>Redemption: disputeRedemption(redeemer, 0)
    Note over Redemption: VULN: no check that SR3.status != Closed
    Redemption->>SR3: collateral += colRedeemed#10;ercDebt += ercDebtRedeemed
    Redemption->>Redemption: dethCollateral += colRedeemed

    Note over SR3,Redemption: SR3 stays Closed forever —#10;credited collateral is permanently unrecoverable
```

---

## Impact

- **Direct, permanent fund loss**: collateral credited onto a Closed Short Record
  can never be paid out to anyone through any protocol function.
- **Accounting corruption**: the protocol's global collateral total is inflated by
  the exact amount that is now stuck, compounding the loss with an inaccurate
  system-wide number.

## Remediation

Skip (or redirect elsewhere) the restoration when the targeted Short Record is
already closed:

```diff
             for (uint256 i = incorrectIndex; i < decodedProposalData.length; i++) {
                 currentProposal = decodedProposalData[i];

                 STypes.ShortRecord storage currentSR = s.shortRecords[d.asset][currentProposal.shorter][currentProposal.shortId];
+                if (currentSR.status == SR.Closed) {
+                    // handle separately — e.g. route to the redeemer/disputer instead of a dead SR
+                    continue;
+                }
                 currentSR.collateral += currentProposal.colRedeemed;
                 currentSR.ercDebt += currentProposal.ercDebtRedeemed;
                 ...
```

## Fix

**Send a closed Short Record's disputed collateral to the TAPP's open Short Record.**
`disputeRedemption()` checks each proposed Short Record's status before restoring it. If it was
closed before the dispute, the collateral and debt are credited to the protocol's own TAPP Short
Record, which is always open, instead of the dead one. Open Short Records are restored exactly as
before. This is the fix DittoETH shipped
([DisputeRedemptionFacet.sol#L86-L101](https://github.com/code-423n4/2024-07-dittoeth/blob/ca3c5bf8e13d0df6a2c1f8a9c66ad95bbad35bce/contracts/facets/DisputeRedemptionFacet.sol#L86-L101)).
The PoC has no market-creation step, so the patched contract opens the TAPP Short Record in its
constructor, as `OwnerFacet.createMarket` does in DittoETH. Storage layout and interface are unchanged.

```diff
             ShortRecord storage currentSR = shortRecords[p.shorter][p.shortId];
+            if (currentSR.status == SR.Closed) currentSR = shortRecords[address(this)][TAPP_SHORT_ID];
             currentSR.collateral += p.colRedeemed;
             currentSR.ercDebt += p.ercDebtRedeemed;
 ...
+    // FIX: the protocol's own (TAPP) Short Record, created open when the market is
+    // created (OwnerFacet.createMarket: createShortRecord(asset, address(this), SR.FullyFilled, ...)).
+    uint8 internal constant TAPP_SHORT_ID = 2; // C.SHORT_STARTING_ID
+
+    constructor() {
+        shortRecords[address(this)][TAPP_SHORT_ID] = ShortRecord(0, 0, SR.FullyFilled);
+    }
```

**Why it stops the exploit.** The loss happens when the dispute restores 5 ETH of collateral
onto SR#3 after an ordinary exit has closed it. With the fix, the loop sees that SR#3 is `Closed`
and credits the TAPP's Short Record instead. SR#3 keeps its stale 15 ETH field (it is not bumped
to 20 ETH). The TAPP's Short Record, which is open, now holds 5 ETH of collateral and 2000 of
debt. The global `dethCollateral` grows by exactly that amount. The PoC's `run()` requires SR#3
to be re-credited, so on the patched code it reverts at that check.

**Provenance.** The C4 report's only suggestion was to reopen the closed Short Record. The
reporter warned that this could be abused to dodge liquidation. DittoETH did not reopen it: in
the next audited codebase ([code-423n4/2024-07-dittoeth](https://github.com/code-423n4/2024-07-dittoeth),
README: "Disputing a `Closed` SR (exited) gives everything to the TAPP"), a closed Short Record's
proposed amounts are merged into the TAPP Short Record. The real `merge()` also books yield and
fees, which this reduced PoC does not model.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t.sol](patch/src/test/34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t.sol);
[test/34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t_patch.sol](test/34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t_patch.sol)
runs the same `Exploit` and the same propose → exit → dispute sequence against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_disputingAClosedShortRecordPermanentlyLocksCollateral` (control, original code) | PASS: closed SR#3 re-credited from 15 to 20 ETH, any later exit reverts |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts at its harm check; SR#3 stays at 15 ETH / 6000 debt; TAPP Short Record (open) holds 5 ETH / 2000 debt; `dethCollateral` grows by exactly 5 ETH |
| `test_patched_disputeRestoresOpenShortRecords` (dispute still works) | PASS: in a slate of one closed and one open SR, the open SR gets back 30 ETH / 9000 debt and can still exit; only the closed SR's 5 ETH goes to the TAPP |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the status check that sends the
credit to the TAPP's Short Record.

## How to reproduce

```bash
export PATH="$HOME/.foundry/bin:$PATH"
cd 34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t_exp
forge test -vvv
```

Both tests pass: the main PoC runs the full propose → exit → dispute sequence and
asserts the closed Short Record's collateral field is re-credited (from 15 to 20
ether) yet permanently unrecoverable (a further exit attempt reverts), while the
protocol's global total was bumped by the stuck 5 ether. The control test shows
that when the Short Record stays open through the dispute, the same credit lands
correctly and remains claimable — isolating the bug to the missing status check.

---

## Sources

- AuditVault finding: [34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t.md](https://github.com/Auditware/AuditVault/blob/main/findings/34176-h-06-closing-a-sr-during-a-wrong-redemption-proposal-leads-t.md)
- Original report: [code4rena.com/reports/2024-03-dittoeth](https://code4rena.com/reports/2024-03-dittoeth) — [H-06]
- Reduced source: [github.com/code-423n4/2024-03-dittoeth](https://github.com/code-423n4/2024-03-dittoeth) @ `91faf46078bb6fe8ce9f55bcb717e5d2d302d22e` — `contracts/facets/RedemptionFacet.sol#L267-L268`, `contracts/libraries/AppStorage.sol#L92`

**Taxonomy (AuditVault):** `genome/griefing` · `genome/direct-drain` · `genome/liquidation-underwater` · `sector/governance` · `sector/lending` · `severity/high`
