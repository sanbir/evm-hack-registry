# Cedro — liquidation bonus is zero above 100 percent LTV

> **Vulnerability classes:** vuln/logic/liquidation-logic · vuln/logic/reward-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/37521-liquidation-bonus-is-0-when-currentltv-1e18-zokyo-none-cedro_exp.sol](test/37521-liquidation-bonus-is-0-when-currentltv-1e18-zokyo-none-cedro_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37521-liquidation-bonus-is-0-when-currentltv-1e18-zokyo-none-cedro.md -->
<!-- date: 2024-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — at **1.2e18** LTV the discount stays **0**. A **1000** debt seizes **1000** collateral. The **10 percent** max discount would seize **1100**. The unpaid bonus is **100** |
| **Protocol** | Cedro `LiquidationManager.liquidate` |
| **Vulnerable code** | `discount` is assigned only inside `if (currentLTV < 1e18)` |
| **Bug class** | No liquidation bonus once LTV reaches 100 percent |
| **Finding** | Zokyo — Cedro Finance, 19 March 2024 · id 37521 |
| **Report** | [Zokyo Cedro Finance report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-03-19-Cedro%20Finance.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/37521-liquidation-bonus-is-0-when-currentltv-1e18-zokyo-none-cedro.md) |
| **Status** | Acknowledged by the client as a spiral guard. The report still recommends a discount. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`liquidate` computes a discount only when `currentLTV < 1e18`, using `1e36 / currentLTV - 0.999e18`, capped by `liqMaxDiscount`. At **1.2e18** that branch is skipped and `discount` stays **0**.

A debt of **1000** then seizes `1000 * (1e18 + 0) / 1e18 = 1000` collateral. `liqMaxDiscount` is **0.1e18**. Applying it seizes **1100**. The liquidator is unpaid by **100** collateral, which is the bonus the report says is needed for someone to liquidate.

`run()` does not warp.

## The vulnerable code

```solidity
uint256 discount;
if (currentLTV < 1e18) {
    discount = 1e36 / currentLTV - 999000000000000000;
    if (discount > config.liqMaxDiscount) {
        discount = config.liqMaxDiscount;
    }
}
// @> VULN: currentLTV >= 1e18 leaves discount at 0, so the bonus is not paid
lastDiscount = discount;
seized = debt * (1e18 + discount) / 1e18;
```

The fixed function sets `discount = config.liqMaxDiscount` when `currentLTV` is not below **1e18**. The same **1000** debt at **1.2e18** LTV then seizes **1100**.

## Root cause

The discount expression is gated on LTV being under 100 percent. The positions that most need a liquidator are the ones at or above that line, and those are exactly the ones that pay a zero bonus.

## Preconditions

- `currentLTV` is **1.2e18**.
- Debt is **1000**. Collateral price is 1, so seized units equal the discounted debt.
- `liqMaxDiscount` is **0.1e18**. The manager holds at least **1100** collateral. Here it holds **2000**.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. The liquidator calls `liquidate(1.2e18, 1000, liquidator)`.
2. `currentLTV < 1e18` is false. `discount` stays **0**.
3. Seized collateral is **1000**.
4. **1000** collateral is transferred. The fair amount at the max discount is **1100**.
5. The unpaid bonus is **100**.

Control: the same inputs, with the else branch setting the discount to **0.1e18**. The liquidator receives **1100** collateral.

## Diagrams

```mermaid
flowchart TD
  A["currentLTV is 1.2e18 and the debt is 1000"] --> B["The discount branch requires LTV below 1e18"]
  B --> C["The branch is skipped and discount stays 0"]
  C --> D["Seized collateral is 1000"]
  D --> E["Liquidator receives 1000"]
  E --> F["Max discount of 10 percent would seize 1100"]
  F --> G["Unpaid bonus is 100"]
```

## Impact

A liquidator who repays **1000** of debt receives **1000** collateral and **0** bonus. The configured maximum bonus would have paid **100** more, for a seize of **1100**. At this LTV there is no payment for taking the position, so the debt can sit unliquidated.

## Remediation

When `currentLTV` is at least **1e18**, set the discount to `liqMaxDiscount` instead of leaving it at **0**.

## Fix

**Default the liquidation discount to liqMaxDiscount so LTV at or above 1e18 pays the max bonus.**
`discount` now starts at `config.liqMaxDiscount` instead of 0. Below 1e18 LTV the existing formula
still replaces it and is capped as before. The stale `VULN` comment is replaced by a note on the
new behavior. Nothing else changes: the storage layout, the interface and every line number are
as before.

```diff
     function liquidate(uint256 currentLTV, uint256 debt, address liquidator) external virtual returns (uint256 seized) {
-        uint256 discount;
+        uint256 discount = config.liqMaxDiscount; // FIX: at or above 1e18 LTV the max bonus applies
         if (currentLTV < WAD) {
             discount = 1e36 / currentLTV - 999000000000000000;
             if (discount > config.liqMaxDiscount) {
                 discount = config.liqMaxDiscount;
             }
         }
-        // @> VULN: currentLTV >= 1e18 leaves discount at 0, so the bonus is not paid
+        // FIX: below 1e18 the formula above replaces the default, capped at liqMaxDiscount
         lastDiscount = discount;
         seized = debt * (WAD + discount) / WAD;
         lastSeized = seized;
```

**Why it stops the exploit.** The harm is the zero bonus at 1.2e18 LTV: 1000 of debt seized 1000
collateral. With the fix the skipped branch leaves `discount` at the **0.1e18** cap, so the same
liquidation seizes **1100** and the liquidator is paid the **100** bonus. The run's check that the
stored discount is 0 (`require(discount == 0)`) reverts with `discount`, so the whole run is rolled
back and the manager keeps its 2000 collateral. Re-running the same liquidation after the revert
stores a 0.1e18 discount and transfers 1100.

**Provenance.** Zokyo's recommendation: assign a discount to liquidations above 1e18 LTV. The
report does not name a value. Cedro acknowledged the finding without changing the code. Its reason
is that a zero bonus avoids a toxic liquidation spiral (it cites
[arXiv 2212.07306](https://arxiv.org/pdf/2212.07306.pdf)). The report lists no fix commit. The patch
pays the configured cap, `liqMaxDiscount`, the same value as the PoC's own `LiquidationManagerFixed`
control. It sets the cap as the default instead of adding an `else` branch: the result is the same
and every line number stays put. This synthetic has no per-position collateral. A real deployment
would also cap the seize at the borrower's collateral, because above 1e18 LTV the position cannot
cover debt plus bonus.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37521-liquidation-bonus-is-0-when-currentltv-1e18-zokyo-none-cedro.sol](patch/src/test/37521-liquidation-bonus-is-0-when-currentltv-1e18-zokyo-none-cedro.sol);
[test/37521-liquidation-bonus-is-0-when-currentltv-1e18-zokyo-none-cedro_patch.sol](test/37521-liquidation-bonus-is-0-when-currentltv-1e18-zokyo-none-cedro_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_bonus_is_zero_above_one_wad` (control, original code) | PASS: discount 0, seized 1000, unpaid bonus 100 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `discount`; manager keeps 2000; the same liquidation then stores 0.1e18 and seizes 1100 |
| `test_patched_discountCurveStillWorks` (functionality) | PASS: 0.95e18 LTV still uses the formula (53631578947368421 discount), 0.5e18 is capped at 0.1e18, exactly 1e18 now gets 0.1e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops where `lastDiscount` now stores the
0.1e18 default instead of 0.

## Sources

- [AuditVault finding 37521](https://github.com/Auditware/AuditVault/blob/main/findings/37521-liquidation-bonus-is-0-when-currentltv-1e18-zokyo-none-cedro.md)
- [Zokyo Cedro Finance report, 19 March 2024](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-03-19-Cedro%20Finance.md)

### Taxonomy

- `severity/high`
- `vuln/logic/liquidation-logic`
- `vuln/logic/reward-calculation`
