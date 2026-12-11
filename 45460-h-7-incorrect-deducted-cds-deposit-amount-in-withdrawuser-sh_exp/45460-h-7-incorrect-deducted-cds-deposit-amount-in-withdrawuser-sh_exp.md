# Autonomint: withdrawUser pays 900 CDS when 700 of the deposit is left

> **Vulnerability classes:** `vuln/logic/liquidation-logic` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45460-h-7-incorrect-deducted-cds-deposit-amount-in-withdrawuser-sh.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The withdrawing CDS owner receives 900. Only 700 of that deposit is left. The other depositor is short 200 |
| **Vulnerable contract** | `CdsPool.withdrawUser` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Leftover liquidation capacity is treated as the amount already used |

## TL;DR

`liquidationAmount` on an opted-in CDS position is the liquidation capacity still left, not the amount already consumed. The position deposited 1000, opted in 400, and has 100 of that capacity left, so 300 was used and 700 remains. `withdrawUser` deducts `1000 - 100 = 900` from `totalCdsDepositedAmount` and pays 900. The pool started with 1700 of cash (700 left plus another depositor's 1000) and finishes with 800. The other depositor's record is still 1000.

## The vulnerable code

```solidity
uint256 deposit = depositedAmount[user];
uint256 leftLiquidation = liquidationAmount[user];
// @> VULN: liquidationAmount is the remainder, so this deducts more than the deposit left
totalCdsDepositedAmount -= (deposit - leftLiquidation);
require(asset.transfer(user, deposit - leftLiquidation), "pay");
```

The finding's expression is `depositedAmount - liquidationAmount`. The amount that should be deducted is `depositedAmount - (initialLiquidationAmount - liquidationAmount)`.

## Root cause

The same field is read as if it were the consumed liquidation. It is the unused remainder, so the subtraction removes too much from the global total and the payout matches that wrong figure.

## Preconditions

- Deposited 1000, initial liquidation opt-in 400, leftover liquidation 100.
- Another depositor has 1000 with no liquidation.
- The pool holds 1700, the cash still backing both remaining deposits.

## Attack walkthrough

1. Read the global total. It is 1700.
2. Withdraw. The deduction and the transfer are both 900.
3. The owner holds 900. The global total is 800. Pool cash is 800.
4. The other 1000 deposit is short 200.

## Diagrams

```mermaid
flowchart TD
    A["Deposit 1000 with 400 opted in and 100 still unused"] --> B["300 was already used so 700 remains"]
    B --> C["VULN deducts 1000 minus the leftover 100"]
    C --> D["Owner is paid 900"]
    D --> E["Pool cash is 800 and the other 1000 deposit is short 200"]
```

## Impact

The withdrawing owner takes 200 CDS that belongs to the other depositor. `totalCdsDepositedAmount` is 200 below the deposit that is still recorded for that other user. Deducting the true remainder pays 700 and leaves 1000 of cash.

## Remediation

Deduct `depositedAmount - (initialLiquidationAmount - liquidationAmount)` from the global total, and pay that same left deposit.

## Fix

**Deduct and pay the deposit that is left, not deposit minus the leftover liquidation.**
`withdrawUser` now subtracts `depositedAmount - (initialLiquidationAmount - liquidationAmount)`
from `totalCdsDepositedAmount` and transfers that same amount. Only the two expressions
change; storage layout and the external interface are the same.

```diff
     function withdrawUser(address user) external {
         uint256 deposit = depositedAmount[user];
         uint256 leftLiquidation = liquidationAmount[user];
-        // @> VULN: liquidationAmount is the remainder, so this deducts more than the deposit left
-        totalCdsDepositedAmount -= (deposit - leftLiquidation);
-        require(asset.transfer(user, deposit - leftLiquidation), "pay");
+        // FIX: liquidationAmount is the remainder; the deposit left is deposit - (initial - remainder)
+        totalCdsDepositedAmount -= deposit - (initialLiquidationAmount[user] - leftLiquidation);
+        require(asset.transfer(user, deposit - (initialLiquidationAmount[user] - leftLiquidation)), "pay");
         depositedAmount[user] = 0;
     }
```

**Why it stops the exploit.** The overpayment comes from reading the unused remainder (100) as
if it were the liquidation already consumed. With the fix the consumed part is `400 - 100 = 300`,
so the deduction and the payout are both `1000 - 300 = 700`. The global total goes from 1700 to
1000, the other depositor's record, and the pool keeps 1000 CDS to back it. The PoC's `run()`
requires a 900 payout, so on the patched pool it reverts with `withdraw pays 900` and the
withdrawal is rolled back.

**Provenance.** The finding's mitigation
([Sherlock issue #563](https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/563)):
`totalCdsDepositedAmount -= depositedAmount - (initialLiquidationAmount - liquidationAmount)`.
The sponsor confirmed it, and Sherlock records the fix in Autonomint/Blockchain PR #15, but that
repository is not public, so the shipped code could not be compared. The patch applies the
recommended expression to the deduction and, because this reduced model pays the same figure,
to the transfer as well.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45460-h-7-incorrect-deducted-cds-deposit-amount-in-withdrawuser-sh.sol](patch/src/test/45460-h-7-incorrect-deducted-cds-deposit-amount-in-withdrawuser-sh.sol);
[test/45460-h-7-incorrect-deducted-cds-deposit-amount-in-withdrawuser-sh_patch.sol](test/45460-h-7-incorrect-deducted-cds-deposit-amount-in-withdrawuser-sh_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdraw_pays_900` (control, original code) | PASS: owner paid 900, total falls to 800, other depositor short 200 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `withdraw pays 900`; pool keeps 1700 CDS. The same withdrawal without the PoC's checks pays 700 and leaves 1000 total and 1000 cash |
| `test_patched_withdrawalsPayLeftDeposit` (functionality) | PASS: positions with no opt-in or no liquidation used are paid in full (1000, 500), the 300-liquidated one gets 700, total and cash drain to exactly 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the deduction that now removes 700.

## How to reproduce

```bash
cd 45460-h-7-incorrect-deducted-cds-deposit-amount-in-withdrawuser-sh_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45460-h-7-incorrect-deducted-cds-deposit-amount-in-withdrawuser-sh.md
- Sherlock contest: https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/563
- Reduced source: `test/45460-h-7-incorrect-deducted-cds-deposit-amount-in-withdrawuser-sh.sol`, from CDSLib.withdrawUser
