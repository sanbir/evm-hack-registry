# Threshold USD — mintList early-return lets depositors run away with collateral

> **Vulnerability classes:** wrong-condition · direct-drain · liquidation-underwater

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/54691-…sol](test/54691-requirevalidadjustmentincurrentmode-bypass-when-not-in-mintl.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/54691-requirevalidadjustmentincurrentmode-bypass-when-not-in-mintl.md -->
<!-- date: 2023-06 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/cantina` · `severity/high` · `sector/cdp` · `sector/lending` · `sector/stable` · genome: `wrong-condition` · `direct-drain` · `liquidation-underwater`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — undercollateralized troves after deprecation; THUSD peg / system solvency at risk |
| **Protocol** | Threshold USD — `BorrowerOperations._requireValidAdjustmentInCurrentMode` |
| **Vulnerable code** | `if (!thusdToken.mintList(address(this))) return;` |
| **Bug class** | Early-return skips ICR invariants |
| **Finding** | Cantina — Threshold USD, Jun 2023 · #54691 · reporter **Alex The Entreprenerd** |
| **Report** | [cantina_threshold_usd_june2023.pdf](https://cdn.cantina.xyz/reports/cantina_threshold_usd_june2023.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/54691-requirevalidadjustmentincurrentmode-bypass-when-not-in-mintl.md) |
| **Fix** | commit e05abc — same checks for normal and deprecated states |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. When `BorrowerOperations` is removed from `thUSD.mintList`, adjustment guards early-return.
2. ICR / recovery-mode checks never run for `withdrawColl`.
3. Alice withdraws nearly all collateral without repaying debt.
4. Trove ICR collapses to ~0 while bad debt remains against the system.

## Diagrams

```mermaid
flowchart TD
  A["Alice openTrove 300% ICR"] --> B["remove mintList BO"]
  B --> C["withdrawColl almost all"]
  C --> D["_requireValidAdjustment early return"]
  D --> E["Trove left with dust coll and full debt"]
  E --> F["System undercollateralized / peg risk"]
```

## Impact

All depositors on a deprecated `BorrowerOperations` instance can exit collateral without repayment, leaving underwater debt that threatens THUSD for that deployment.

## Sources

- [AuditVault #54691](https://github.com/Auditware/AuditVault/blob/main/findings/54691-requirevalidadjustmentincurrentmode-bypass-when-not-in-mintl.md)
- [Cantina Threshold USD Jun 2023](https://cdn.cantina.xyz/reports/cantina_threshold_usd_june2023.pdf)
- Finding quotes `BorrowerOperations.sol#L542-L557`; fix commit e05abc

## Fix

**Drop the mintList early return so adjustment checks always run.** `_requireValidAdjustmentInCurrentMode` no longer returns when `BorrowerOperations` is off the mint list. The MCR, NICR, and recovery-mode requires that follow that branch now run in both states. Storage layout and the external interface are unchanged. This is the fix Threshold shipped ([commit e05abc2](https://github.com/Threshold-USD/dev/commit/e05abc29676bc3ce86469a91a49ec62e9a8255e6)).

```diff
     ) internal view {
-        /*
-         * If contract has been removed from the thUSD mintlist remove the adjustment restrictions
-         * // TODO: Can we just run away once deprecated?
-         */
-        // FIX: do not return early — enforce the same collateralization invariants
-        if (!thusdToken.mintList(address(this))) { // @> VULN: early return skips ICR checks when not on mintList
-            return;
-        }
-
-        // --- normal-mode checks (skipped when not on mintList) ---
+        // Same ICR and recovery checks whether or not this contract is on the mint list.
         if (_isRecoveryMode) {
             require(!_isDebtIncrease, "no debt increase in recovery");
             require(_collWithdrawal == 0, "no coll withdraw in recovery");
```

**Why it stops the exploit.** The attack withdraws 300 ether − 1 wei of collateral against 100 ether of debt. The new ICR is 0 and MCR is 1.1e18, so `withdrawColl` reverts with `ICR < MCR`. That reverts `run()`: Alice's COLL balance stays 0, `BorrowerOperations` still holds 300 ether, and no THUSD is minted. A withdrawal that leaves ICR equal to MCR still succeeds after deprecation (190 ether out, 110 ether left, ICR 1.1e18).

**Provenance.** Cantina's short-term recommendation was to keep the same invariants for a deprecated system and not return early. Threshold did that in commit e05abc2 (21 Jun 2023), deleting the mint-list special case so the normal-mode and recovery-mode checks always run. The report quotes a bare `return`. The commit deletes the branch that was in the repo that day, which called `_requireICRisAboveMCR` and then returned, so recovery-mode and TCR checks were skipped; the sponsor's tests flip those recovery-mode withdrawals from success to revert. This reduction follows the report's bare `return` and has no TCR. Deleting that return leaves its MCR, NICR, and recovery-mode requires to run in both states, which is the end state of the commit.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/54691-requirevalidadjustmentincurrentmode-bypass-when-not-in-mintl.sol](patch/src/test/54691-requirevalidadjustmentincurrentmode-bypass-when-not-in-mintl.sol);
[test/54691-requirevalidadjustmentincurrentmode-bypass-when-not-in-mintl_patch.sol](test/54691-requirevalidadjustmentincurrentmode-bypass-when-not-in-mintl_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/54691-requirevalidadjustmentincurrentmode-bypass-when-not-in-mintl_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `run()` completes. The headless vulnerable replay withdraws 299999999999999999999 COLL |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ICR < MCR`; Alice COLL 0, BorrowerOperations keeps 300000000000000000000 COLL, trove debt 0 |
| `test_patched_safeWithdrawStillWorksWhenDeprecated` (functionality) | PASS: after mint-list removal, a withdrawal to ICR 1100000000000000000 pays Alice 190000000000000000000 COLL; 1 wei further reverts and the trove stays |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed guard. "Go to the fix" stops on the `ICR < MCR` require in `_requireValidAdjustmentInCurrentMode`.
