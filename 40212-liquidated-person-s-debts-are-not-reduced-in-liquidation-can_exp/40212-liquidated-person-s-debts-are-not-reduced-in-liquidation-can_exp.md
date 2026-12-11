# Cryptex: liquidation seizes collateral twice because the debt is never reduced

> **Vulnerability classes:** `vuln/logic/liquidation-logic` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/40212-liquidated-person-s-debts-are-not-reduced-in-liquidation-can.md -->
<!-- date: 2024-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 2000 collateral taken while the borrower still owes 1000 |
| **Vulnerable contract** | `Vault.liquidate` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-09 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Missing `modifyPosition` after a liquidation payout |

## TL;DR

`liquidate` sends the user's collateral to the liquidator and burns TCAP. It never calls `modifyPosition`, so `debtOf` stays 1000. The borrower can deposit another 1000 and be liquidated again. The liquidator finishes with 2000 collateral. The borrower still owes 1000 and has none. The control subtracts the burned amount from the debt, so the second liquidation reverts and the borrower keeps the second 1000.

## Background

Cantina's September 2024 Cryptex review of `Vault.sol`. The proof logs collateral at 0 after `liquidate` while `mintedValueOfUser` is unchanged. The recommended line is `modifyPosition(_toMintId(user, pocketId), -burnAmount)`. Cryptex fixed it in commits 50c7925a and 441a8137.

## The vulnerable code

```solidity
// @> VULN: modifyPosition is skipped, so debtOf[user] stays and the position can be liquidated again
pocket.withdraw(user, liquidationReward, msg.sender);
TCAPV2.burn(msg.sender, burnAmount);
emit Liquidated(msg.sender, user, pocketId, liquidationReward, burnAmount);
```

## Root cause

The payout and the burn are not paired with an update of the liquidated position. The position stays underwater for as long as any collateral is added later.

## Preconditions

- The borrower has 1000 collateral and 1000 debt, and the position is liquidatable.
- The liquidator holds TCAP equal to the burn amount, as in the report's proof, which mints TCAP to the caller.
- `liquidate` is callable by that liquidator. It is not an owner action.

## Attack walkthrough

1. The borrower opens a 1000 collateral / 1000 debt position. The pocket holds the 1000.
2. The first `liquidate` burns 1000 TCAP and sends the 1000 collateral to the liquidator. Debt stays 1000.
3. The borrower deposits another 1000. Debt is still 1000, so the position is liquidatable.
4. The second `liquidate` sends that 1000 as well.
5. The liquidator holds 2000. The borrower holds 0 and still owes 1000.

## Diagrams

```mermaid
flowchart TD
    A["Borrower opens 1000 collateral and 1000 debt"] --> B["First liquidate pays the 1000 out"]
    B --> C["VULN skips modifyPosition so the debt stays 1000"]
    C --> D["Borrower deposits another 1000"]
    D --> E["Second liquidate seizes that 1000 too"]
    E --> F["Liquidator holds 2000 and the debt is still 1000"]
    C --> G["Control subtracts burnAmount from the debt"]
    G --> H["Second liquidate reverts and the borrower keeps 1000"]
```

## Impact

The liquidator receives 2000 collateral for a 1000 debt that is never cleared. The extra 1000 is collateral the control leaves with the borrower. The borrower has no collateral and still owes 1000.

## Remediation

Before the payout, call `modifyPosition` with `-burnAmount`, as in the Cantina recommendation, and refuse a second liquidation once the debt is zero.

## Fix

**Reduce the borrower's debt by the burned TCAP before paying out the collateral.** `liquidate`
now subtracts `burnAmount` from `debtOf[user]` before `pocket.withdraw`, which is this model's
version of the `modifyPosition(-burnAmount)` call Cryptex added
([tcapv2.0 commit 50c7925a](https://github.com/cryptexfinance/tcapv2.0/commit/50c7925a6c3f309de1ec1ac1c16e55792a14efef)).
One line changes; storage layout and interface are unchanged.

```diff
         require(debtOf[user] > 0 && collateralOf[user] > 0, "healthy");
         uint256 liquidationReward = collateralOf[user];
         collateralOf[user] = 0;
-        // @> VULN: modifyPosition is skipped, so debtOf[user] stays and the position can be liquidated again
+        debtOf[user] -= burnAmount; // FIX: modifyPosition(-burnAmount) before the payout, so the burned TCAP repays the debt
         pocket.withdraw(user, liquidationReward, msg.sender);
         TCAPV2.burn(msg.sender, burnAmount);
         emit Liquidated(msg.sender, user, pocketId, liquidationReward, burnAmount);
```

**Why it stops the exploit.** The second seizure needs the debt to survive the first
liquidation. With the fix, the first liquidation burns 1000 TCAP and takes the debt from 1000 to
0, so when the borrower deposits another 1000 the position is no longer liquidatable: the second
`liquidate` fails the existing `debtOf[user] > 0` check and reverts with `healthy`. `run()`
reverts as a whole, so the liquidator ends with 0 seized. Played step by step, the first
liquidation still pays the liquidator 1000 for the 1000 TCAP burned, and the borrower keeps the
second 1000. A burn larger than the outstanding debt underflows and reverts.

**Provenance.** Cantina recommended calling
`$.modifyPosition(_toMintId(user, pocketId), -burnAmount.toInt256())` before the payout. Cryptex
added that call in commit 50c7925a (right after `pocket.withdraw`), and in
[commit 441a8137](https://github.com/cryptexfinance/tcapv2.0/commit/441a8137e18067ae8932813671e57e30203c86fb)
moved it ahead of the burn and the payout, also moving `TCAPV2.burn` before `pocket.withdraw`.
The patch adopts only the debt update, on the line before the payout where the shipped code ends
up; checked subtraction stands in for `modifyPosition`. The burn/withdraw reorder is a separate
ordering change and is left out. The real `liquidate` also rejects `burnAmount > mintAmount`
and enforces health-factor bounds, which this model does not have.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/40212-liquidated-person-s-debts-are-not-reduced-in-liquidation-can.sol](patch/src/test/40212-liquidated-person-s-debts-are-not-reduced-in-liquidation-can.sol);
[test/40212-liquidated-person-s-debts-are-not-reduced-in-liquidation-can_patch.sol](test/40212-liquidated-person-s-debts-are-not-reduced-in-liquidation-can_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_liquidation_seizes_another_1000` (control, original code) | PASS: liquidator holds 2000 collateral, debt still 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `healthy`; 0 seized, no debt or collateral left booked |
| `test_patched_secondDepositIsKept` (attack steps one by one) | PASS: first liquidation pays 1000 and clears the 1000 debt; second reverts with `healthy`; borrower keeps 1000 in the pocket |
| `test_patched_liquidationReducesDebtByBurn` (partial liquidation) | PASS: burning 400 leaves 600 debt; a burn of 1000e18 + 1 reverts with an arithmetic underflow |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Vault. "Go to the fix" stops on the `healthy` check that now
reverts the second liquidation, because the first one already repaid the debt.

## How to reproduce

```bash
cd 40212-liquidated-person-s-debts-are-not-reduced-in-liquidation-can_exp
forge test -vv
```

`test_exploit_second_liquidation_seizes_another_1000` asserts 2000 seized and debt still 1000. `test_control_clearing_debt_stops_the_second_seizure` asserts the second call reverts and the borrower keeps 1000. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/40212-liquidated-person-s-debts-are-not-reduced-in-liquidation-can.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_cryptex_sep2024.pdf
