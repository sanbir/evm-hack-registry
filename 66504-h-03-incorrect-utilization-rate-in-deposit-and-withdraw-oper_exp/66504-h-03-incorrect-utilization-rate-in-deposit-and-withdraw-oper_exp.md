# Regnum: a deposit prices utilization on stale debt and refunds 160 raUSD

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66504-h-03-incorrect-utilization-rate-in-deposit-and-withdraw-oper.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Borrower is refunded 160 raUSD of interest that should have been charged |
| **Vulnerable contract** | `LendingPool.updateInterestRatesAndLiquidity` |
| **Attacker EOA** | `0x0000000000000000000000000000000000066504` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Utilization reads `totalUsage` from the last debt action |

## TL;DR

`updateInterestRatesAndLiquidity` adds the new deposit to `totalLiquidity` and then computes utilization from `reserve.totalUsage`. That field is only written on borrow, repay, and liquidation. Accrued debt lives in `normalizedDebt`. After a 1000 raUSD deposit the pool has 2000 liquidity, stale usage 400, and real debt 800. The rate is 20 percent instead of 40 percent. `settle` charges 160 raUSD and refunds the other 160 from a 320 raUSD escrow. The control, which rates on normalized debt, refunds nothing.

## Background

Pashov Audit Group's Regnum Aurum review dated 2025-06-26, finding H-03. The report shows `totalUsage` assigned only inside `_borrow`, `_repay`, and `finalizeLiquidation`. Deposit and withdraw call `updateInterestRatesAndLiquidity` without refreshing usage first, so the borrow rate and the protocol fee are computed on a stale, lower utilization.

## The vulnerable code

```solidity
if (liquidityAdded > 0) {
    reserve.totalLiquidity += liquidityAdded;
}
uint256 totalDebt = reserve.totalUsage;
// @> VULN: utilization is calculated from stale totalUsage, not the interest-accrued debt
uint256 utilizationRate = calculateUtilizationRate(reserve.totalLiquidity, totalDebt);
currentUsageRate = utilizationRate;
```

`calculateUtilizationRate` is `usage * 1e18 / liquidity`. Here that is `400 ether * 1e18 / 2000 ether = 0.2 ether`.

## Root cause

Interest accrual updates the normalized debt and does not write `totalUsage`. The next deposit still divides the old usage by the new, larger liquidity. The charged interest is `normalizedDebt * currentUsageRate / 1e18`, so the stale rate is applied to the real debt and the borrower pays too little.

## Preconditions

- `totalLiquidity` is 1000 ether, `totalUsage` is 400 ether, and `normalizedDebt` is 800 ether.
- The borrower prepaid 320 ether, which is one period of interest at the true 40 percent rate.
- A supplier deposits 1000 ether. That deposit is a normal user action, not an admin call.

## Attack walkthrough

1. The supplier deposits 1000 raUSD. Liquidity becomes 2000. `totalUsage` stays 400.
2. Utilization is stored as 0.2 ether.
3. `settle` charges `800 ether * 0.2 = 160 ether`.
4. The escrow was 320 ether. The difference, 160 ether, is transferred to the borrower.
5. The control rates on the 800 ether of normalized debt, stores 0.4 ether, charges 320 ether, and refunds 0.

## Diagrams

```mermaid
flowchart TD
    A["Liquidity 1000, stale usage 400, accrued debt 800"] --> B["Supplier deposits 1000"]
    B --> C["VULN sets utilization to 400 over 2000"]
    C --> D["Rate stored is 20 percent"]
    D --> E["settle charges 160 and refunds 160 raUSD"]
    B --> F["Control uses normalized debt 800"]
    F --> G["Control charges 320 and refunds 0"]
```

## Impact

The borrower receives 160 ether of raUSD that was reserved as interest for lenders. The true charge on 800 ether of debt at 40 percent is 320 ether. The protocol and the suppliers are short that 160 ether for the period. The control leaves the borrower's balance at 0.

## Remediation

Set `reserve.totalUsage` from the normalized debt before `calculateUtilizationRate`. Deposit, withdraw, borrow, repay, and liquidation should all read the same accrued usage.

## Fix

**Refresh totalUsage to the accrued debt before computing utilization.** `updateInterestRatesAndLiquidity`
now assigns `reserve.totalUsage = reserve.normalizedDebt` before it reads usage and divides by
`totalLiquidity`. That is the only change: the storage layout, the interface, `deposit` and `settle`
are as before.

```diff
         if (liquidityTaken > 0) {
             reserve.totalLiquidity -= liquidityTaken;
         }
+        reserve.totalUsage = reserve.normalizedDebt; // FIX: refresh usage to the accrued debt first
         uint256 totalDebt = reserve.totalUsage;
-        // @> VULN: utilization is calculated from stale totalUsage, not the interest-accrued debt
         uint256 utilizationRate = calculateUtilizationRate(reserve.totalLiquidity, totalDebt);
         currentUsageRate = utilizationRate;
     }
```

**Why it stops the exploit.** The harm comes from the 0.2 rate: stale usage 400 over the
post-deposit liquidity 2000. With the fix, usage is set to the 800 of accrued debt first, so the
rate is 0.4, `settle` charges `800 * 0.4 = 320` and the refund from the 320 escrow is 0. The run's
check that it got the stale rate (`require(rate == 0.2 ether)`) reverts with `rate`, the whole run
is rolled back, and the borrower holds 0 raUSD while the escrow keeps its 320. Running the same
deposit and `settle` outside the exploit stores 0.4 and refunds 0.

**Provenance.** Pashov's review marks H-03 as Resolved and recommends updating `reserve.totalUsage`
before the utilization rate is computed. The fix commit is not public. Pashov's later
[2025-11-27 review of Regnum Aurum](https://github.com/pashov/audits/blob/master/team/md/Regnum%20Aurum-security-review_2025-11-27.md)
quotes the shipped `ReserveLibrary.updateInterestRatesAndLiquidity`, which now runs
`reserve.totalUsage = IDebtToken(reserve.reserveDebtTokenAddress).totalSupply();` right before
`calculateUtilizationRate(reserve.totalLiquidity, reserve.totalUsage)`. The debt token's total
supply is the interest-accrued debt; in this model that value is `reserve.normalizedDebt`, so the
patch assigns it at the same point.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66504-h-03-incorrect-utilization-rate-in-deposit-and-withdraw-oper.sol](patch/src/test/66504-h-03-incorrect-utilization-rate-in-deposit-and-withdraw-oper.sol);
[test/66504-h-03-incorrect-utilization-rate-in-deposit-and-withdraw-oper_patch.sol](test/66504-h-03-incorrect-utilization-rate-in-deposit-and-withdraw-oper_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_stale_usage_refunds_160_ether` (control, original code) | PASS: rate 0.2, 160 charged, 160 refunded to the borrower |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `rate`; borrower holds 0, escrow 320; the same deposit then stores 0.4 and `settle` charges 320, refunds 0 |
| `test_patched_depositRatesOnAccruedDebt` (functionality) | PASS: with usage equal to debt the rate is unchanged (0.2); with debt accrued to 800 the rate is 0.4 and a 400 prepayment refunds only the 80 excess |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops on the line that sets `totalUsage` to the
accrued debt.

## How to reproduce

```bash
cd 66504-h-03-incorrect-utilization-rate-in-deposit-and-withdraw-oper_exp
forge test -vv
```

`test_exploit_stale_usage_refunds_160_ether` asserts a 0.2 rate, 160 interest, and a 160 refund. `test_control_accrued_debt_charges_the_full_320` asserts a 0.4 rate and a 0 refund. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66504-h-03-incorrect-utilization-rate-in-deposit-and-withdraw-oper.md
- Report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-06-26.md
