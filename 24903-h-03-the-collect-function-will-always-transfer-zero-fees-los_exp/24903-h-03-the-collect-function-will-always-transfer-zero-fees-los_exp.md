# Timeswap V2 — collect() always transfers zero fees then burns the fee position

> **Vulnerability classes:** fee-calculation, fee-theft, fee-accounting

> **Reproduction:** self-contained Foundry PoC (only `forge-std`) — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC: [test/24903-h-03-the-collect-function-will-always-transfer-zero-fees-los_exp.sol](test/24903-h-03-the-collect-function-will-always-transfer-zero-fees-los_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/24903-h-03-the-collect-function-will-always-transfer-zero-fees-los.md -->
<!-- date: 2023-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Fee position burned while pool transfers zero fees — permanent fee loss |
| **Protocol** | Timeswap V2 |
| **Vulnerable code** | `TimeswapV2LiquidityToken` (see `@>` in synthetic) |
| **Finding** | Code4rena · #24903 |
| **Report** | [https://code4rena.com/reports/2023-01-timeswap](https://code4rena.com/reports/2023-01-timeswap) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/24903-h-03-the-collect-function-will-always-transfer-zero-fees-los.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC |
| **Compiler** | `^0.8.24` |

---

## TL;DR

collect() always transfers zero fees then burns the fee position. Harm demonstrated: **Fee position burned while pool transfers zero fees — permanent fee loss**.

---

## The vulnerable code

See `test/24903-h-03-the-collect-function-will-always-transfer-zero-fees-los.sol` — the blamed line is marked `// @> VULN`.

---

## Root cause

See the synthetic header comment and the AuditVault finding for the full root-cause write-up. The Playground preserves the vulnerable line verbatim and asserts the concrete harm in `Exploit.run()`.

## Attack walkthrough

1. Deploy the reduced vulnerable system (CREATE order: MockPool, TimeswapV2LiquidityToken).
2. Seed the preconditions from the finding (approvals, balances, whitelist).
3. Execute the attack path; the `@>` line runs.
4. `require(...)` asserts the harm.

## Diagrams

```mermaid
flowchart TD
    A["Attacker / user drives entrypoint"] --> B["Vulnerable contract path"]
    B --> C["@> VULN line executes"]
    C --> D["Harm: Fee position burned while pool transfers zero fees — permane"]
```

## Impact

Fee position burned while pool transfers zero fees — permanent fee loss

## Taxonomy

- fee-calculation, fee-theft, fee-accounting

## Fix

**Compute fee amounts before transferFees.** `collect` reads `long0Fees`, `long1Fees` and `shortFees` from the fee position, then calls `pool.transferFees` with those amounts, then burns them. That is the only change: the storage layout and the function's interface stay as they are. This is the reorder Timeswap confirmed for H-03.

```diff
-    /// @notice Verbatim order from TimeswapV2LiquidityToken.collect (audited):
-    ///         transferFees is called with the still-zero locals, then getFees
-    ///         computes the real amounts, then burn destroys them.
+    /// @notice Fees are read first, then transferFees sends those amounts,
+    ///         then burn destroys them. The audited collect() called
+    ///         transferFees while long0Fees/long1Fees/shortFees were still 0.
     function collect(CollectParam calldata param)
         external
         returns (uint256 long0Fees, uint256 long1Fees, uint256 shortFees)
     {
-        // transfer the fees amount to the recipient
-        // FIX: move this call AFTER getFees() so the computed amounts are transferred
-        pool.transferFees(param.strike, param.maturity, param.to, long0Fees, long1Fees, shortFees); // @> VULN: long0Fees/long1Fees/shortFees still 0
-
         // (long0Fees, long1Fees, shortFees) = _feesPositions[id][msg.sender].getFees(...)
         FeesPosition storage fp = feesOf[msg.sender];
         long0Fees = fp.long0Fees < param.long0FeesDesired ? fp.long0Fees : param.long0FeesDesired;
         long1Fees = fp.long1Fees < param.long1FeesDesired ? fp.long1Fees : param.long1FeesDesired;
         shortFees = fp.shortFees < param.shortFeesDesired ? fp.shortFees : param.shortFeesDesired;
+
+        // transfer the fees amount to the recipient
+        // after getFees, so the pool sends the computed amounts
+        pool.transferFees(param.strike, param.maturity, param.to, long0Fees, long1Fees, shortFees);
```

**Why it stops the exploit.** The run collects a position of 100 ether long0, 50 ether long1 and 25 ether short. `transferFees` now sends those amounts, so the recipient's long0 balance is 100 ether. `Exploit.run` then hits `require(pool.long0Bal(RECIPIENT) == 0)` and reverts with `harm: expected zero long0 transfer`. The run rolls back: the recipient's balances stay 0 and the fee position stays 100, 50 and 25 ether. Collecting that same position afterwards pays those amounts and burns them.

**Provenance.** Timeswap confirmed this fix ([vhawk19 on H-03](https://github.com/code-423n4/2023-01-timeswap-findings/issues/121#issuecomment-1422586075)): move `transferFees` to after the fee amounts are calculated, which is the mitigation in the finding. The linked monorepo pull request (`Timeswap-Labs/Timeswap-V2-Monorepo` #256) no longer resolves. Current [`collect`](https://github.com/Timeswap-Labs/Timeswap-V2-Contracts/blob/main/v2-token/contracts/TimeswapV2LiquidityToken.sol) still computes `getFeesAndShortReturned` before any transfer; that later function sends the amounts with `option.transferPosition` and also tracks `shortReturned`. This reduction has no callback and still calls `pool.transferFees`, so the patch only reorders that call.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/24903-h-03-the-collect-function-will-always-transfer-zero-fees-los.sol](patch/src/test/24903-h-03-the-collect-function-will-always-transfer-zero-fees-los.sol);
[test/24903-h-03-the-collect-function-will-always-transfer-zero-fees-los_patch.sol](test/24903-h-03-the-collect-function-will-always-transfer-zero-fees-los_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_collect_transfers_zero_and_burns_fees` (control, original code) | PASS: recipient long0, long1 and short stay 0; the 100, 50 and 25 ether position is burned |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `harm: expected zero long0 transfer`; the position is still 100 ether long0 after the rollback; a later collect pays 100 ether long0 |
| `test_patched_collectPaysComputedFees` (functionality) | PASS: a full collect pays 100, 50 and 25 ether and burns the position; a collect of 40, 10 and 0 ether leaves 60, 40 and 25 ether |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on `transferFees`, which now sends the computed amounts.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/24903-h-03-the-collect-function-will-always-transfer-zero-fees-los.md)
- [Code4rena report](https://code4rena.com/reports/2023-01-timeswap)
- Reduced from: `code-423n4/2023-01-timeswap packages/v2-token/src/TimeswapV2LiquidityToken.sol collect()`
