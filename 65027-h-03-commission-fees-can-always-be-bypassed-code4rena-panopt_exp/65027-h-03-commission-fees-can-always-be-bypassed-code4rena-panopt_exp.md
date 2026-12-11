# Panoptic — commission fees can always be bypassed

> **Vulnerability classes:** fee-calculation · fee-theft · variant · fee-accounting

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/65027-h-03-commission-fees-can-always-be-bypassed-code4rena-panopt_exp.sol](test/65027-h-03-commission-fees-can-always-be-bypassed-code4rena-panopt_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65027-h-03-commission-fees-can-always-be-bypassed-code4rena-panopt.md -->
<!-- date: 2025-12 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH — settle-premium then burn pays zero commission while honest burn would pay** |
| **Protocol** | Panoptic |
| **Vulnerable code** | `CollateralTracker` |
| **Bug class** | fee-calculation |
| **Finding** | Code4rena — Panoptic, 2025-12 · #65027 · reporter **prk0** |
| **Report** | [code4rena.com/reports/2025-12-panoptic-next-core](https://code4rena.com/reports/2025-12-panoptic-next-core) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65027-h-03-commission-fees-can-always-be-bypassed-code4rena-panopt.md) |
| **Status** | Audit finding — caught in review, not exploited on-chain. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps
the vulnerable logic **verbatim** (marked `@> VULN`) and reduces dependencies
to the minimum needed to show the claimed harm.

---

## TL;DR

1. settleBurn takes commission = min(premiumFee, notionalFee).
2. _settleOptions passes long=short=amm=0 so notionalFee = 0 → commission 0.
3. If realizedPremium == 0 the whole fee block is skipped.
4. User settles premium first, then burns, and pays nothing.

---

## The vulnerable code

See `test/65027-h-03-commission-fees-can-always-be-bypassed-code4rena-panopt.sol` — the `@> VULN` marker is on the blamed line (line 110 in the synthetic).

## Root cause

min(premium, notional) with zero notional on settle path; gate on realizedPremium != 0.

## Preconditions

Protocol operating conditions that make the path reachable (see finding report). No exotic privileges beyond those the real call path requires.

## Attack walkthrough

From [output.txt](output.txt): the `Exploit.run()` path executes the attack end-to-end and `require`s the harm.

## Diagrams

```mermaid
flowchart TD
    A[Setup reduced protocol state] --> B[Trigger vulnerable path]
    B --> C[VULN line executes]
    C --> D[Harm asserted]
```

## Impact

Protocol commission revenue fully avoidable on exit.

## Fix

**Charge the premium fee as commission when settling premium.** When `settleBurn` is called
with `shortAmount == 0` and `longAmount == 0`, which is how the settle-premium path calls it,
the commission is now the premium fee alone instead of `min(premiumFee, notionalFee)` with a
notional fee of 0. Every other call still takes the minimum. No storage, interface or other
logic changes; the two comments that described the warden's suggested version are updated to
match. This is the conditional Panoptic shipped
([commit 5bff34b](https://github.com/panoptic-labs/panoptic-v2-core/commit/5bff34b98471fed7258b14db8459a917284479d2)).

```diff
-        // FIX: remove the realizedPremium != 0 gate; when long==short==0 use
-        // premium fee alone as commission.
-        if (realizedPremium != 0) { // @> VULN: gate skips fees on burn-after-settle; settle path min(notional=0)=0
+        // The gate stays (as in Panoptic's fix): with no premium there is no premium fee,
+        // and the premium is charged when it is settled (see the FIX below).
+        if (realizedPremium != 0) {
             uint256 commissionFee;
             {
 ...
                 uint256 commissionFeeN =
                     Math.mulDivRoundingUp(commissionN, 10 * riskParameters.notionalFee, DECIMALS);
 
-                // min(premium, notional) - notional is 0 in settle-premium flow
-                commissionFee = Math.min(commissionFeeP, commissionFeeN); // @> VULN: min with notionalFee=0
+                // handle the short/long amount being 0, which happens during settlePremium calls
+                if (shortAmount == 0 && longAmount == 0) {
+                    commissionFee = commissionFeeP; // FIX: settle-premium pays the premium fee
+                } else {
+                    commissionFee = Math.min(commissionFeeP, commissionFeeN);
+                }
             }
```

**Why it stops the exploit.** The bypass has two halves: settling premium on its own computes
`min(premiumFee, 0) = 0`, and the burn that follows has `realizedPremium = 0` and skips the fee
block. With the fix the settle step charges 10% of the 50,000 premium, 5000, the same commission
an honest one-step burn pays (`min(5000, 100000)`). The burn still skips the fee block, which is
now correct because the premium's commission was already paid. The exploit's
`require(commissionAfterBypass == 0)` therefore reverts with `commission not bypassed` and the
whole run is rolled back. Replaying settle-then-burn by hand debits 50,000 premium plus 5000
commission, the same as the honest burn.

**Provenance.** Panoptic's mitigation of this finding is commit `5bff34b`, listed in the
[C4 mitigation review](https://github.com/code-423n4/2026-02-panoptic-next-core-mitigation)
("Prevent commission bypass", mitigation confirmed). The warden recommended two changes: the
`shortAmount == 0 && longAmount == 0` branch and removing the `realizedPremium != 0` gate.
Panoptic shipped only the branch and kept the gate, and the patch does the same: once the
settle path charges the premium fee, a burn with no premium owes no premium fee, so
`min(premiumFee, notionalFee)` would be 0 there anyway. The commit's other edits (merging the
`unchecked` blocks, wrapping `tokenPaid +=` in `unchecked`) do not touch this bug and are left
out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65027-h-03-commission-fees-can-always-be-bypassed-code4rena-panopt.sol](patch/src/test/65027-h-03-commission-fees-can-always-be-bypassed-code4rena-panopt.sol);
[test/65027-h-03-commission-fees-can-always-be-bypassed-code4rena-panopt_patch.sol](test/65027-h-03-commission-fees-can-always-be-bypassed-code4rena-panopt_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: settle then burn pays 0 commission; an honest burn would pay 5000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `commission not bypassed`; settle then burn by hand pays 5000 and debits 55,000 in total |
| `test_patched_bothExitsPaySameCommission` (functionality) | PASS: honest burn and settle-then-burn both pay 5000 and leave the same balance |
| `test_patched_burnStillTakesMinOfFees` (functionality) | PASS: a burn with a small notional still pays the smaller notional fee, 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `CollateralTracker`. "Go to the fix" stops on the settle-premium
branch that now charges the 5000 premium fee.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65027-h-03-commission-fees-can-always-be-bypassed-code4rena-panopt.md)
- [Code4rena report](https://code4rena.com/reports/2025-12-panoptic-next-core)
- Protocol source: https://github.com/code-423n4/2025-12-panoptic
