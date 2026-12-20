# DESK / HMX — Incorrect margin calculation due to inconsistent realized and unrealized balances

> **Vulnerability classes:** vuln/logic/liquidation-logic · misassumption/math-is-safe · novelty/variant

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC. Full trace:
> [output.txt](output.txt). PoC:
> [test/53108-incorrect-margin-calculation-due-to-inconsistent-realized-an_exp.sol](test/53108-incorrect-margin-calculation-due-to-inconsistent-realized-an_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53108-incorrect-margin-calculation-due-to-inconsistent-realized-an.md -->
<!-- date: 2025-01 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/lending` · `sector/perpetuals` · `platform/cantina` · `severity/high` · genome: `liquidation-logic` · `variant` · `direct-drain` · `liquidation-underwater`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — two economically identical positions report different margins; a user can be incorrectly liquidated solely because of the realized/unrealized split |
| **Protocol** | DESK / HMX — `LiquidationHandler` margin calculation |
| **Vulnerable code** | `_executeAction` margin math: CF applied only to positive unsettled PnL while realized is already CF'd |
| **Bug class** | Inconsistent collateral-factor application across realized vs unrealized settlement balances |
| **Finding** | Cantina — HMX, January 2025 · #53108 · reporter **Tripathi** |
| **Report** | [cantina_competition_hmx_january2025.pdf](https://cdn.cantina.xyz/reports/cantina_competition_hmx_january2025.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/53108-incorrect-margin-calculation-due-to-inconsistent-realized-an.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Liquidation margin = `getSubaccountTotalMargin` (realized, CF already applied) + unsettled PnL.
2. Unsettled PnL only gets the collateral factor when **positive**; negative unsettled is left raw.
3. Realizing part of a loss changes the realized/unrealized split without changing net equity — but the reported margin jumps.
4. With CF=0.9 and MMR=45: position A (realized 600, uPnL −500) → margin 40 (liquidatable); after realizing 100 → margin 50 (safe). Same economics, opposite liquidation outcome.

## Diagrams

```mermaid
flowchart TD
  A["Position net equity = +100"] --> B["Split A: realized 600 / uPnL -500"]
  A --> C["Split B: realized 500 / uPnL -400"]
  B --> D["margin = 600*0.9 + (-500) = 40"]
  C --> E["margin = 500*0.9 + (-400) = 50"]
  D --> F{"MMR = 45?"}
  E --> F
  F -->|"Split A"| G["Incorrectly liquidatable"]
  F -->|"Split B"| H["Safe"]
```

## Impact

Incorrect liquidations (or incorrectly spared accounts) purely from how much PnL has been settled — not from true risk.

## Sources

- [AuditVault finding #53108](https://github.com/Auditware/AuditVault/blob/main/findings/53108-incorrect-margin-calculation-due-to-inconsistent-realized-an.md)
- [Cantina HMX Jan 2025 report](https://cdn.cantina.xyz/reports/cantina_competition_hmx_january2025.pdf)
- Reduced from LiquidationHandler margin math quoted in the finding (DESK/HMX audit scope)

## Fix

**Aggregate realized and unrealized settlement before applying the collateral factor.**
`evaluateLiquidation` reads the raw realized settlement balance, adds unsettled PnL, and
applies the settlement collateral factor once to that net, and only when the net is
positive. Storage layout and the external interface are unchanged. This is the
recommendation in the Cantina HMX / DESK report (finding 3.1.1).

```diff
         int256 _unsettledE18 = _totalUPnLE18 - _totalFundingFeeE18 - _borrowingFeeE18;
 
-        // Apply collateral factor if unsettled balance is positive
-        if (_unsettledE18 > 0) {
-            _unsettledE18 =
-                _unsettledE18 * int256(assetService.collateralFactors(settlementToken)) / int256(BPS);
-        }
         // FIX: aggregate realized + unrealized BEFORE applying the CF once.
-        totalMarginWithUnsettledE18 = assetService.getSubaccountTotalMargin(subaccount) + _unsettledE18; // @> VULN: CF only on +unsettled; realized CF'd separately
+        // Realized is read raw so the haircut is not applied twice. CF still
+        // applies only when the aggregated settlement net is positive, matching
+        // AssetService (positive collateral is haircut; debt is not).
+        int256 _netSettlementE18 = assetService.realizedSettlement(subaccount) + _unsettledE18;
+        if (_netSettlementE18 > 0) {
+            _netSettlementE18 =
+                _netSettlementE18 * int256(assetService.collateralFactors(settlementToken)) / int256(BPS);
+        }
+        totalMarginWithUnsettledE18 = _netSettlementE18;
```

**Why it stops the exploit.** The harm is that two splits of the same +100 net report
different margins: realized 600 / uPnL −500 yields 40, realized 500 / uPnL −400 yields 50,
so MMR 45 liquidates only the first. After the fix both nets are +100, both margins are
90, and neither account is flagged. `run()` still requires the two margins to differ, so
it reverts with `margins should differ due to bug`. Replaying the two splits on the
patched handler returns 90 and 90, and `lastWouldLiquidate` is false for both.

**Provenance.** Cantina finding 3.1.1 (Tripathi) recommends aggregating realized and
unrealized balances before applying collateral factors
([report](https://cdn.cantina.xyz/reports/cantina_competition_hmx_january2025.pdf)).
The report has no fix log or sponsor response. Public mirrors of `hmx-orderbook` still
show the vulnerable `LiquidationHandler`; `TradeOnDESK/v2-evm` has no such handler; the
official orderbook repo is private, so no shipped fix was found. The patch reads the
PoC's raw `realizedSettlement` mapping (the reduction of `collaterals[subaccount][settlementToken]`),
adds unsettled, and applies CF only when the net is positive, matching AssetService's
rule that a haircut applies to positive collateral and not to debt. This reduction has
only the settlement token; a production handler would keep other collateral legs from
`getSubaccountTotalMargin`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/53108-incorrect-margin-calculation-due-to-inconsistent-realized-an.sol](patch/src/test/53108-incorrect-margin-calculation-due-to-inconsistent-realized-an.sol);
[test/53108-incorrect-margin-calculation-due-to-inconsistent-realized-an_patch.sol](test/53108-incorrect-margin-calculation-due-to-inconsistent-realized-an_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: scenario 1 margin 40, scenario 2 margin 50; MMR 45 liquidates only scenario 1 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `margins should differ due to bug`; both splits then report margin 90 and neither is liquidatable |
| `test_patched_evaluateLiquidationStillWorks` (functionality) | PASS: healthy net 250 haircuts to 225; realizing profit or loss leaves the margin unchanged; underwater net −10 is not haircut and is liquidatable |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay
the same run against the fixed handler. "Go to the fix" stops on the assignment that
stores the once-haircut net margin.
