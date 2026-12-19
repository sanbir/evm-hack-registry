# Polynomial — Exchange._liquidate burns too much powerPerp

> **Vulnerability classes:** vuln/liquidation/over-burn · vuln/accounting/asymmetric-settlement

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur_exp.sol](test/20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur.md -->
<!-- date: 2023-03 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/lending` · `platform/code4rena` · `severity/high` · genome: `liquidation-logic` · `direct-drain`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — When ShortCollateral caps collateral returned on an underwater short, Exchange still burns the full debtRepaying of powerPerp from the liquidator |
| **Protocol** | Polynomial Protocol |
| **Finding** | Code4rena — Polynomial Protocol, 2023-03 · #20224 |
| **Report** | [2023-03-polynomial](https://code4rena.com/reports/2023-03-polynomial) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

When ShortCollateral caps collateral returned on an underwater short, Exchange still burns the full debtRepaying of powerPerp from the liquidator

See the vulnerable line marked `// @> VULN` in `test/20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur.sol` and the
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

When ShortCollateral caps collateral returned on an underwater short, Exchange still burns the full debtRepaying of powerPerp from the liquidator

---

## Fix

**Burn only the powerPerp value of the collateral the liquidator receives.** `Exchange.liquidate` still asks `ShortCollateral` for collateral the same way. When that return is at least the claim plus the 10% bonus, the burn stays `debtRepaying`. When the underwater cap returns less, the burn is `totalCollateralReturned * collateralPrice / markPrice`, and never more than `debtRepaying`. Storage layout and the external interface are unchanged. The short is still reduced by `debtRepaying`, and `pool.liquidate` still takes `debtRepaying`.

```diff
         pool.liquidate(debtRepaying);
-        // @> VULN: burns full debtRepaying even when totalCollateralReturned was capped
-        // below the collateral-equivalent of debtRepaying (underwater position).
-        // FIX: burn only the powerPerp amount equivalent to collateral actually received.
-        powerPerp.burn(msg.sender, debtRepaying);
+        // Burn the powerPerp value of the collateral actually transferred.
+        // A solvent return is claim + bonus, so the burn stays debtRepaying.
+        // The underwater cap returns less: burn that smaller value, never more than the debt.
+        uint256 markPrice = shortCollateral.markPrice();
+        uint256 collateralPrice = shortCollateral.collateralPrice();
+        uint256 fullClaim = (debtRepaying * markPrice) / collateralPrice;
+        uint256 fullReturn = fullClaim + (fullClaim * shortCollateral.LIQ_BONUS_WAD()) / 1e18;
+        uint256 toBurn = debtRepaying;
+        if (totalCollateralReturned < fullReturn) {
+            toBurn = (totalCollateralReturned * collateralPrice) / markPrice;
+            if (toBurn > debtRepaying) toBurn = debtRepaying;
+        }
+        powerPerp.burn(msg.sender, toBurn);
```

**Why it stops the exploit.** The run liquidates a 1000e18 short that has 500e18 collateral left, with `markPrice` 1e18 and `collateralPrice` 0.25e18. The claim plus bonus is 4400e18, so the cap still transfers 500e18. That collateral is worth 125e18 powerPerp, and that is what is burned. `run()` still requires a burn of 1000e18, so it reverts with `did not burn full debtRepaying` and the whole call rolls back: the liquidator keeps 1000e18 powerPerp and receives 0 collateral. Calling `liquidate` on that same state without the exploit's check burns 125e18 and transfers 500e18; the liquidator keeps 875e18 powerPerp.

**Provenance.** This is the mitigation Code4rena recommended for H-01 ([2023-03-polynomial](https://code4rena.com/reports/2023-03-polynomial), [issue 226](https://github.com/code-423n4/2023-03-polynomial-findings/issues/226)): burn the powerPerp equivalent of the collateral actually received. mubaris confirmed the issue. The thread and the report do not link a fix commit, and Polynomial's later `fx-contracts` perps code does not contain `Exchange._liquidate`. The recommendation does not mention the 10% liquidation bonus. Burning the gross value of every return would charge a solvent liquidator for that bonus, so the burn drops below `debtRepaying` only when the returned collateral is under claim plus bonus.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur.sol](patch/src/test/20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur.sol);
[test/20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur_patch.sol](test/20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur_patch.sol)
runs the same `Exploit` against it.

```bash
cd 20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: liquidator powerPerp balance 0, collateral balance 500e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `did not burn full debtRepaying`; balances roll back to 1000e18 powerPerp and 0 collateral; the same `liquidate` then burns 125e18 and transfers 500e18 |
| `test_patched_solventLiquidationBurnsDebtAndPaysBonus` (functionality) | PASS: a 100e18 solvent close burns 100e18 and pays 110e18; a 200e18 partial close burns 200e18 and pays 220e18, leaving 800e18 short and 4780e18 collateral |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed exchange. "Go to the fix" stops on the assignment that sets `toBurn` to 125e18.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/20224-h-01-exchange-liquidate-function-can-cause-liquidator-to-bur.md)
- [Code4rena report](https://code4rena.com/reports/2023-03-polynomial)
- Reduced source: synthetic reconstruction of the blamed functions from the contest repo (see finding for verbatim snippets).
