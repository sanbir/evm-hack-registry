# Mellow Flexible Vaults — protocol fee multi-accrual in submitReports

> **Vulnerability classes:** vuln/logic/fee-calculation · wrong-state · fee-accounting

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/62109-h-4-protocol-fee-multiple-accrual-in-oraclesubmitreports-she_exp.sol](test/62109-h-4-protocol-fee-multiple-accrual-in-oraclesubmitreports-she_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62109-h-4-protocol-fee-multiple-accrual-in-oraclesubmitreports-she.md -->
<!-- date: 2025-07 -->

**AuditVault taxonomy:** `severity/high` · `sector/oracle` · `platform/sherlock` · `fee-calculation` · `fee-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — same time window charged once per asset report; LPs diluted |
| **Protocol** | Mellow Flexible Vaults Oracle / FeeManager / ShareModule |
| **Vulnerable code** | `FeeManager.updateState` returns early for non-base assets |
| **Bug class** | Fee timestamp not advanced per report / only on base asset |
| **Finding** | Sherlock 2025-07-mellow-flexible-vaults · #62109 · **H-4** |
| **Report** | [sherlock-audit/2025-07-mellow-flexible-vaults-judging](https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62109-h-4-protocol-fee-multiple-accrual-in-oraclesubmitreports-she.md) |
| **Status** | Fixed by protocol (PR #6). Reproduced as standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Each `handleReport` accrues protocol fees from last timestamp → now.
2. `updateState` only writes the timestamp when the asset is the base asset.
3. Non-base-first batch re-accrues the same year three times → >300e18 fees vs 100e18 fair.

---

## The vulnerable code

```solidity
function updateState(address asset, uint256 priceD18) external {
    if ($.baseAsset[vault] != asset) {
        return; // @> VULN — timestamp not advanced
    }
    $.timestamps[vault] = block.timestamp;
}
```

---

## Root cause

Fee accrual is per-report, but the clock only advances on the base asset. Non-base reports leave `timestamps[vault]` unchanged, so each subsequent report in the same batch recharges the full elapsed interval.

## Attack walkthrough

1. 1000e18 shares, 10% protocol fee, last timestamp = now − 365 days.
2. `submitReports([nonBase, nonBase, base])`.
3. Fee recipient receives >300e18 shares (finding threshold); fair single accrual is 100e18.

## Diagrams

```mermaid
sequenceDiagram
    participant Oracle
    participant Vault
    participant FeeManager
    Oracle->>Vault: handleReport nonBase
    Vault->>FeeManager: calculateFee full year
    FeeManager-->>Vault: 100e18 fees minted
    Vault->>FeeManager: updateState nonBase
    Note over FeeManager: early return timestamp stale
    Oracle->>Vault: handleReport nonBase2
    Vault->>FeeManager: calculateFee full year AGAIN
    Oracle->>Vault: handleReport base
    Vault->>FeeManager: calculateFee full year AGAIN
    FeeManager->>FeeManager: timestamp finally updates
```

## Impact

Protocol fees can be charged N times per batch of N assets when non-base assets are ordered first, diluting LPs by minting excess fee shares.

## Sources

- [AuditVault finding #62109](https://github.com/Auditware/AuditVault/blob/main/findings/62109-h-4-protocol-fee-multiple-accrual-in-oraclesubmitreports-she.md)
- [Sherlock issue #167](https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging/issues/167)
- Reduced source: `FeeManager.sol` / `Oracle.sol` @ `eca8836`

## Fix

**Charge the protocol fee only on the base-asset report.** `FeeManager.calculateFee` now accrues the time-based protocol fee only when `asset` is the vault's base asset. Non-base reports still call `updateState`, which still returns without writing `timestamps[vault]`; they no longer mint fee shares for the open window. Storage layout and the external interface are unchanged. This is the fix Mellow shipped ([PR #6](https://github.com/mellow-finance/flexible-vaults/pull/6/files)): protocol fee is taken once, on the base-asset report.

```diff
-    function calculateFee(address vault, address, uint256, uint256 totalShares)
+    function calculateFee(address vault, address asset, uint256, uint256 totalShares)
         external
         view
         returns (uint256 shares)
     {
-        uint256 timestamp = timestamps[vault];
-        if (timestamp != 0 && block.timestamp > timestamp) {
-            // protocolFeeD6 * elapsed / (365 days * 1e6)
-            shares += Math.mulDiv(totalShares, protocolFeeD6 * (block.timestamp - timestamp), 365 days * 1e6);
+        if (asset == baseAsset[vault]) {
+            uint256 timestamp = timestamps[vault];
+            if (timestamp != 0 && block.timestamp > timestamp) {
+                // protocolFeeD6 * elapsed / (365 days * 1e6)
+                shares += Math.mulDiv(totalShares, protocolFeeD6 * (block.timestamp - timestamp), 365 days * 1e6);
+            }
         }
     }
```

**Why it stops the exploit.** The run still submits three reports after one year, non-base first. The first two `calculateFee` calls now return 0 because those assets are not the base asset, even though `timestamps[vault]` is still a year old. The base-asset report then mints the single 100e18 fee (10% of 1000e18) and `updateState` writes the current timestamp. The exploit's `require(feeShares > 300 ether, "Fee recipient shares mismatch")` fails, and the run is rolled back.

**Provenance.** Sherlock issue #167 recommended updating the timestamp even when the asset is not the base asset. Mellow's merged fix instead moved protocol-fee accrual inside `if (asset == $.baseAsset[vault])` in `calculateFee` (PR #6). The patch applies that `calculateFee` change to this PoC's reduced `FeeManager`. PR #6 also changed performance-fee arithmetic; that part is unrelated to this finding and is not included. `updateState` is left as in the original.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/62109-h-4-protocol-fee-multiple-accrual-in-oraclesubmitreports-she.sol](patch/src/test/62109-h-4-protocol-fee-multiple-accrual-in-oraclesubmitreports-she.sol); [test/62109-h-4-protocol-fee-multiple-accrual-in-oraclesubmitreports-she_patch.sol](test/62109-h-4-protocol-fee-multiple-accrual-in-oraclesubmitreports-she_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: three-report batch mints more than 300e18 fee shares; fair single accrual is 100e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Fee recipient shares mismatch`; the same three-report batch mints 100e18 once |
| `test_patched_baseReportStillAccruesOnce` (functionality) | PASS: a base-asset report still mints 100e18 and advances the timestamp; a later non-base report adds no fee |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `FeeManager`. "Go to the fix" stops on the `calculateFee` check that skips the protocol fee for a non-base asset.
