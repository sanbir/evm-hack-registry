# Yearn yBOLD — Deposit after loss report free-rides collateral recovery

> **Vulnerability classes:** frontrun-exposure · direct-drain · liquidation-logic

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt). PoC:
> [test/57687-h-2-attacker-can-deposit-after-the-keeper-reports-a-loss-but_exp.sol](test/57687-h-2-attacker-can-deposit-after-the-keeper-reports-a-loss-but_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57687-h-2-attacker-can-deposit-after-the-keeper-reports-a-loss-but.md -->
<!-- date: 2025-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — attacker free-rides recovery for ~33% of prior depositor funds (finding PoC ~32.5%) |
| **Protocol** | Yearn yBOLD Liquity v2 Stability Pool strategy |
| **Vulnerable code** | `report()` / `harvestAndReport` books loss from free BOLD only while unrealized coll gains exist |
| **Bug class** | Temporary PPS depression between loss report and coll auction |
| **Finding** | Sherlock 2025-05-yearn-ybold · #57687 · H-2 · reporters **0x15**, **Obsidian** |
| **Report** | [sherlock-audit/2025-05-yearn-ybold-judging](https://github.com/sherlock-audit/2025-05-yearn-ybold-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/57687-h-2-attacker-can-deposit-after-the-keeper-reports-a-loss-but.md) |
| **Status** | Valid high; management can enable the loss path via health-check settings |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Victim deposits into the strategy.
2. Stability Pool liquidation burns BOLD; collateral gains are **unrealized**.
3. Keeper `report()` books a loss (PPS drops) because harvest only counts free BOLD.
4. Attacker deposits at the depressed PPS (mints excess shares).
5. `tend` auctions coll → BOLD; next `report` books profit; attacker redeems **more than deposited**.

---

## The vulnerable code

```solidity
function report() external returns (uint256 profit, uint256 loss) {
    // @> VULN: free BOLD only — unrealized coll gains ignored → temporary loss
    uint256 newTotalAssets = harvestAndReport();
    // FIX: mark coll to market, or delay loss until auction settles
    ...
}
```

Management can disable health checks / set a high loss limit so the temporary loss is accepted.

---

## Root cause

Strategy accounting is BOLD-only between liquidation and collateral auction. A `report` in that window socializes an *unrealized* loss into PPS. Late depositors mint cheap shares that claim the recovery when coll is sold.

---

## Preconditions

- Prior depositors in the strategy.
- A Stability Pool liquidation that reduces BOLD while leaving coll gains.
- Management allows the loss to report (`setDoHealthCheck(false)` or non-zero loss limit).
- Attacker can deposit after the loss report and before tend/report of the recovery.

---

## Attack walkthrough

1. Victim deposits 100e18.
2. Simulate liquidation: −50e18 BOLD, +50e18 unrealized coll value.
3. `report()` → totalAssets = 50e18 (loss booked).
4. Attacker deposits 100e18 → mints 200e18 shares at half PPS.
5. `tend` + `report` restore 50e18; attacker redeems ~133e18 → **+33e18 profit**, victim −33e18.

---

## Diagrams

```mermaid
sequenceDiagram
    participant V as Victim
    participant S as Strategy
    participant K as Keeper
    participant A as Attacker
    V->>S: deposit 100 BOLD
    Note over S: SP liquidation -50 BOLD +coll
    K->>S: report loss
    Note over S: PPS halves
    A->>S: deposit 100 BOLD at low PPS
    K->>S: tend auction coll
    K->>S: report profit
    A->>S: redeem for ~133 BOLD
    Note over A,V: Attacker +33, victim -33
```

---

## Impact

Prior depositors permanently lose a large fraction of assets to a well-timed deposit between loss report and collateral realization. Finding PoC shows >30% theft of a depositor's funds.

---

## Taxonomy

- `genome: frontrun-exposure`, `direct-drain`, `liquidation-logic`
- `severity/high` · `sector/vault` · `sector/yield-aggregator` · `platform/sherlock`

---

## Fix

**Count collateral awaiting auction in the strategy's reported assets.** `harvestAndReport()`
now returns free BOLD plus `unrealizedCollateralValue`, the BOLD value of the Stability Pool
collateral the strategy has not auctioned yet. Only that returned expression changes (plus
two comments); storage layout and interface are unchanged.

```diff
-    /// @dev harvestAndReport: only counts free BOLD, not unrealized collateral.
+    /// @dev harvestAndReport: free BOLD plus the BOLD value of collateral awaiting auction.
     function harvestAndReport() public view returns (uint256) {
-        return asset.balanceOf(address(this));
+        return asset.balanceOf(address(this)) + unrealizedCollateralValue; // FIX: mark pending coll to market
     }
 
     /// @dev Keeper report — books loss when BOLD dropped but coll not yet sold.
     function report() external returns (uint256 profit, uint256 loss) {
         // Health check would block large losses; management disabled it.
-        uint256 newTotalAssets = harvestAndReport(); // @> VULN: ignores unrealized coll gains → temporary loss
+        uint256 newTotalAssets = harvestAndReport(); // FIX: includes unrealized coll gains -> no temporary loss
```

**Why it stops the exploit.** The attack needs `report()` to book the liquidation as a loss so
the share price halves before the attacker deposits. With the fix the keeper's report sees
50e18 BOLD + 50e18 pending collateral = 100e18, the same as before the liquidation, so it books
`loss = 0` and the share price stays at 1.0. The exploit's own check for a 50e18 loss fails and
`run()` reverts with `loss booked`. Replaying the steps without that check: the attacker mints
100e18 shares for 100e18 BOLD, the collateral sale adds no profit (it was already counted), and
both attacker and victim redeem exactly 100e18. A real loss (collateral worth less than the
BOLD burned) is still reported, and the health check still rejects it when enabled.

**Provenance.** Derived. Yearn did not ship a fix: [Sherlock issue #155](https://github.com/sherlock-audit/2025-05-yearn-ybold-judging/issues/155)
is labelled *Sponsor Confirmed* / *Won't Fix* and proposes no mitigation, and the audited
`Strategy.sol` documents that `estimatedTotalAssets()` "Does not account for pending
collateral reward value". The patch takes the first option in the PoC's own `FIX` comment:
mark pending collateral to market in the harvest/report valuation. In the real strategy that
would mean adding `SP.getDepositorCollGain()` and the COLL held by the strategy and the auction,
valued with the `COLL_PRICE_ORACLE` it already uses in `_tend()`; the synthetic contract
already tracks that value as `unrealizedCollateralValue`. An oracle-valued mark can still
differ from the auction proceeds, so a residual gap remains in the real strategy, bounded by
the auction discount rather than the whole collateral value.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57687-h-2-attacker-can-deposit-after-the-keeper-reports-a-loss-but.sol](patch/src/test/57687-h-2-attacker-can-deposit-after-the-keeper-reports-a-loss-but.sol);
[test/57687-h-2-attacker-can-deposit-after-the-keeper-reports-a-loss-but_patch.sol](test/57687-h-2-attacker-can-deposit-after-the-keeper-reports-a-loss-but_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_depositAfterLossFreeRide` (control, original code) | PASS: loss report halves the price, attacker mints 200e18 shares, profit and victim loss both > 30e18 (~33.3e18) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `loss booked`; manual replay books loss 0, attacker mints 100e18 shares, both redeem exactly 100e18 |
| `test_patched_realLossStillReported` (functionality) | PASS: 50 BOLD burned for 40 of coll books a 10e18 loss (rejected while the health check is on); user redeems 90e18 |
| `test_patched_depositsProfitAndRedeemsWork` (functionality) | PASS: 10e18 yield reported as profit, user redeems 110e18, a later depositor gets its 50e18 back |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Strategy. "Go to the fix" stops on `harvestAndReport()` adding the
pending collateral to the reported assets.

---

## Sources

- [AuditVault finding #57687](https://github.com/Auditware/AuditVault/blob/main/findings/57687-h-2-attacker-can-deposit-after-the-keeper-reports-a-loss-but.md)
- [Sherlock judging issue #155](https://github.com/sherlock-audit/2025-05-yearn-ybold-judging/issues/155)
- Vulnerable source: `sherlock-audit/2025-05-yearn-ybold` → `yv3-liquityv2-sp-strategy` Strategy harvest/report path vs Liquity SP coll gains
