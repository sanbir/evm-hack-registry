# Polynomial — Hedging during liquidation over-hedges the LiquidityPool

> **Vulnerability classes:** vuln/liquidation/incorrect-hedge · vuln/accounting/double-count

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn_exp.sol](test/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn.md -->
<!-- date: 2023-03 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/perpetuals` · `platform/code4rena` · `severity/high` · genome: `liquidation-logic`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Liquidation already balances short inventory and powerPerp burn, but pool.liquidate still hedges again and burns pool funds as fees |
| **Protocol** | Polynomial Protocol |
| **Finding** | Code4rena — Polynomial Protocol, 2023-03 · #20225 |
| **Report** | [2023-03-polynomial](https://code4rena.com/reports/2023-03-polynomial) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

Liquidation already balances short inventory and powerPerp burn, but pool.liquidate still hedges again and burns pool funds as fees

See the vulnerable line marked `// @> VULN` in `test/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn.sol` and the
end-to-end `Exploit.run()` that asserts the harm.

---

## Diagrams

```mermaid
flowchart TD
    A[Setup vulnerable state] --> B[Attacker triggers vulnerable path]
    B --> C["Vulnerable line executes @> VULN"]
    C --> D[Harm asserted in run]
```

---

## Impact

Liquidation already balances short inventory and powerPerp burn, but pool.liquidate still hedges again and burns pool funds as fees

## Fix

**Do not hedge the pool during liquidation.** `LiquidityPool.liquidate` now checks that the caller is `Exchange` and returns. It does not call `_hedge` and it does not add hedge fees to `usedFunds`. `Exchange._liquidate` still reduces the short and burns the same amount of powerPerp. Storage layout and the external interface are unchanged.

```diff
-    /// @dev Faithful reduction of LiquidityPool.liquidate — always hedges.
-    function liquidate(uint256 amount) external {
+    /// @dev Does not hedge. Short inventory and powerPerp already moved by the same amount.
+    function liquidate(uint256) external {
         require(msg.sender == exchange, "ONLY_EX");
         // (markPrice validity omitted)
-        uint256 hedgingFees = _hedge(int256(amount), true);
-        // @> VULN: liquidation already reduced short inventory by `amount` and
-        // burned the same amount of powerPerp, so pool skew did not change —
-        // hedging again over-hedges and burns pool funds as fees.
         // FIX: do not hedge the LiquidityPool during liquidation.
-        usedFunds += int256(hedgingFees);
+        // Short inventory was reduced by this amount and the same amount of
+        // powerPerp was burned, so pool skew did not change. A hedge here
+        // would open extra perp exposure and pay HEDGE_FEE from the treasury.
+        // Exchange still calls this hook; the book and the treasury stay put.
+        return;
     }
```

**Why it stops the exploit.** The attack liquidates 400e18 of a 1000e18 short. Exchange still cuts that short by 400e18 and burns 400e18 powerPerp, so the pool's skew does not change. The pool no longer hedges that amount or pays the 10e18 `HEDGE_FEE`. `run()` then requires `hedgePosition` to have increased by 400e18, sees 0, and reverts with `over-hedged`. On the original code the same run leaves `hedgePosition` at 400e18 and moves 10e18 FEE from the pool's 1000e18 treasury to the fee sink. The patched revert rolls the call back: the treasury stays 1000e18 and the sink stays at 0.

**Provenance.** This is the mitigation in Code4rena H-02 ([2023-03 Polynomial report](https://code4rena.com/reports/2023-03-polynomial), [issue 214](https://github.com/code-423n4/2023-03-polynomial-findings/issues/214)): do not hedge the LiquidityPool during liquidation. Sponsor mubaris confirmed the finding. The report and the confirmation comment contain no code diff, and the contest repository is no longer public. The patch applies that recommendation here by removing the `_hedge` call and the `usedFunds` fee booking. `Exchange._liquidate` is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn.sol](patch/src/test/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn.sol);
[test/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn_patch.sol](test/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn_patch.sol)
runs the same `Exploit` against it.

```bash
cd audits/evm-hack-registry/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `hedgePosition` is 400e18 and the pool treasury falls from 1000e18 to 990e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `over-hedged`; treasury stays 1000e18 and the fee sink stays at 0 |
| `test_patched_liquidationSettlesWithoutHedge` (functionality) | PASS: a 400e18 liquidation leaves a 600e18 short, the rest closes to 0, `hedgePosition` stays 0, treasury stays 1000e18; a new 50e18 short opens; a non-exchange `liquidate` reverts `ONLY_EX` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops on the exchange check in `liquidate`, which now returns without hedging.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/20225-h-02-hedging-during-liquidation-is-incorrect-code4rena-polyn.md)
- [Code4rena report](https://code4rena.com/reports/2023-03-polynomial)
- Reduced source: synthetic reconstruction of the blamed functions from the contest repo (see finding for verbatim snippets).
