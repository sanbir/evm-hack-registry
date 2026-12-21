# USDi — a withdrawal fee priced in USDi is paid in backing

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/arithmetic/decimal-mismatch

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55383-incorrect-fee-handling-during-withdrawals-fixed-consensys-no.md -->
<!-- date: 2025-04 -->

## Key info

| | |
|---|---|
| **Protocol** | USDi |
| **Finding** | ConsenSys Diligence, George Kobakhidze, AuditVault 55383 |
| **Vulnerable code** | `USDiCoin.withdraw` |
| **Harm** | Withdrawing 100 USDi at 2 backing per USDi pays the user 190 backing and the treasury 10. The fee after conversion is 20, so the user keeps 10 that belongs to the treasury. |
| **Chain** | local synthetic |

## TL;DR

`withdraw` calls `getFee` on the USDi amount and then transfers that fee as `backingToken`. At a rate of 2, 100 USDi is 200 backing. Ten percent of the USDi amount is 10, so the user receives 190 and the treasury 10. Ten percent of the backing amount is 20, so the user should receive 180. The difference is 10 backing taken from the fee.

## The vulnerable code

```solidity
fee = getFee(amount, false);
if (fee < minimumFee) {
    fee = minimumFee;
}
uint256 netAmount = amount - fee;
// @> VULN: fee is still a USDi quantity but it is taken in backingToken
feePaid = fee;
userOut = backingAmount - feePaid;
```

The report says the fee has to be computed after `amount` is converted into backing.

## Root cause

`getFee` runs on the USDi quantity. The later `backingToken` transfer and the subtraction from the converted amount both treat that quantity as backing. The two units match only when the rate is 1.

## Preconditions

The caller holds 100 USDi. The coin holds 200 backing. The rate is 2 backing per 1 USDi and the fee is 10 percent. `minimumFee` is 0. Withdrawing is open to the holder. It is not an admin action.

## Attack walkthrough

1. Withdraw 100 USDi.
2. The fee is `100 * 10% = 10` USDi units.
3. Gross backing is 200. The user is assigned `200 - 10 = 190`.
4. The treasury receives 10 backing.
5. The converted net of the post-fee USDi is 180. The user is 10 ahead of that.
6. The coin that applies the 10 percent fee to the 200 backing pays the user 180 and the treasury 20.

## Diagrams

```mermaid
flowchart TD
    A["Withdraw 100 USDi"] --> B["Fee is 10 percent of the USDi amount"]
    B --> C["VULN: that 10 is spent as backing"]
    C --> D["User receives 190 and treasury 10"]
    D --> E["Fee after conversion is 20"]
    E --> F["User keeps the extra 10 backing"]
```

## Impact

The withdrawer keeps 10 backing that the fee schedule assigns to the treasury. The path that converts first pays the treasury 20 and the user 180, so the 10 does not stay with the user.

## Remediation

Convert the USDi amount into backing, then call `getFee` on that backing amount.

## Fix

**Price the withdrawal fee on the converted backing amount.** On the branch that priced the fee from the USDi amount, `withdraw` converts the full amount into backing and calls `getFee` on that backing amount. Storage layout and the `withdraw` signature stay the same. The `feeAfterConvert` branch was already that order and is left as written.

```diff
             feePaid = fee;
             userOut = backingAmount - feePaid;
         } else {
-            // Compute fee, ensure min
-            fee = getFee(amount, false);
+            // Convert the full USDi amount, then price the fee in backingToken.
+            backingAmount = amount * RATE / 1e18;
+            fee = getFee(backingAmount, false);
             if (fee < minimumFee) {
                 fee = minimumFee;
             }
-            uint256 netAmount = amount - fee;
-            backingAmount = amount * RATE / 1e18;
-            convertedNet = netAmount * RATE / 1e18;
-            // @> VULN: fee is still a USDi quantity but it is taken in backingToken
+            uint256 netAmount = backingAmount - fee;
+            convertedNet = netAmount;
+            // Fee and user payout are both backingToken quantities.
             feePaid = fee;
             userOut = backingAmount - feePaid;
         }
```

**Why it stops the exploit.** `run()` withdraws 100 USDi from a coin that holds 200 backing. `getFee(200 ether)` returns 20 ether, so `userOut` is 180 ether and `feePaid` is 20 ether. `run()` requires `userOut == 190 ether` and reverts with `overpaid`. The revert rolls the transfers back: the coin still holds 200 ether of backing, the withdrawer still holds 100 ether of USDi, the treasury holds 0, and the recorded profit is 0.

**Provenance.** This is the order USDi shipped for finding 5.1. The [ConsenSys Diligence resolution](https://diligence.security/audits/2025/04/usdi/) says commit `1ae396b8da0f15367703764e3071e8cdffd926a5` applies the fee after `amount` is converted to `backingAmount`. The deployed `USDiCoin` implementation [`0x500c3c03a906e3004f0a19a4f5d89f0621642784`](https://etherscan.io/address/0x500c3c03a906e3004f0a19a4f5d89f0621642784#code) computes `backingAmount = (amount * currentCPI) / startingCPI`, then `fee = getFee(backingAmount, false)`, and pays the user `backingAmount - fee`. This reduction uses a constant `RATE` of 2 in place of CPI, so the patch applies that convert-then-fee order on the vulnerable branch only. The production function also burns before the transfers and reverts with `Fee exceeds withdrawal amount` when the fee is at least the backing amount; those pieces are outside this unit mismatch, and this reduction keeps its existing transfer order.

**Verified with Foundry.** The patched copy is [patch/src/test/55383-incorrect-fee-handling-during-withdrawals-fixed-consensys-no.sol](patch/src/test/55383-incorrect-fee-handling-during-withdrawals-fixed-consensys-no.sol). [test/55383-incorrect-fee-handling-during-withdrawals-fixed-consensys-no_patch.sol](test/55383-incorrect-fee-handling-during-withdrawals-fixed-consensys-no_patch.sol) runs the same `Exploit` against it. The original [test/55383-incorrect-fee-handling-during-withdrawals-fixed-consensys-no_exp.sol](test/55383-incorrect-fee-handling-during-withdrawals-fixed-consensys-no_exp.sol) is the control.

```bash
cd 55383-incorrect-fee-handling-during-withdrawals-fixed-consensys-no_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_harm_and_control` (control, original code) | PASS: `run()` completes; the user receives 190 ether of backing, the treasury receives 10 ether, and 10 ether of backing remains after the fair 180 ether is forwarded |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `overpaid`; coin backing stays 200 ether, withdrawer USDi stays 100 ether, treasury stays 0 |
| `test_patched_withdrawPaysFeeInBacking` (functionality) | PASS: 100 USDi pays the user 180 ether and the treasury 20 ether; the `feeAfterConvert` path pays the same 180 and 20; 50 USDi pays 90 ether to the user and 10 ether to the treasury; a zero amount reverts `Amount must be greater than 0` and an over-balance withdraw reverts `Insufficient balance` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on `getFee(backingAmount)`, where the fee on 200 backing is 20.

## How to reproduce

```bash
cd 55383-incorrect-fee-handling-during-withdrawals-fixed-consensys-no_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55383-incorrect-fee-handling-during-withdrawals-fixed-consensys-no.md
- ConsenSys Diligence: https://diligence.consensys.io/audits/2025/04/usdi/
