# LEND rewards are paid on a borrow that was just written, so the borrower gets 200 instead of 100

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/incorrect-order-of-operations

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58384-h-15-incorrect-distribution-of-lend-tokens-to-users-sherlock.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 LEND overpaid. The borrower is minted 200. The principal open during the accrual window was 100 |
| **Vulnerable contract** | `LendStorage.handleBorrowCrossChainRequest` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `distributeBorrowerLend` runs after `crossChainCollaterals` already includes the new principal |

## TL;DR

`_handleBorrowCrossChainRequest` updates the borrower's cross-chain collateral row and then calls `distributeBorrowerLend`. That function's `borrowWithInterest` reads the same row. A user who already owed 100, and who is borrowing 100 more, is paid rewards on 200. Distributing first pays 100, which is the principal that was open for the window, and only then stores 200.

## Background

Sherlock's May 2025 LEND contest, issue 773, reported by patitonar and others. The destination-chain handler in `CrossChainRouter` wrote `crossChainCollaterals` and then called `LendStorage.distributeBorrowerLend`. The reward base is `borrowWithInterest`, which walks `crossChainCollaterals` when that mapping is the one populated. The new principal is inside the sum even though it was not borrowed during the accrual window. This model runs the handler directly. The mis-pay is the order of those two writes, not a second chain.

## The vulnerable code

```solidity
uint256 newPrincipleWithAmount = (rows[index].principle * INDEX) / rows[index].borrowIndex;
rows[index].principle = newPrincipleWithAmount + amount;
rows[index].borrowIndex = INDEX;
collaterals[sender][lToken][index] = rows[index];
// @> VULN: distributeBorrowerLend runs after the new principal is stored, so the reward includes principal that was not borrowed during this window
paid = distributeBorrowerLend(lToken, sender);
```

`borrowWithInterest` adds `(principle * index) / storedIndex` when both `srcEid` and `destEid` equal the current endpoint. The index ratio here is 1, so the sum equals the stored principal. After the update that principal is 200, and 200 LEND is minted.

`LendStorageFixed.handleBorrow` mints `row.principle` first, which is 100, and only then adds the new borrow. The user receives 100 LEND and the stored principal ends at 200.

## Root cause

The reward distribution and the principal update share one mapping, and the distribution is second. Anything `borrowWithInterest` reads includes the borrow that the same call just appended. The accrual window did not include that borrow.

## Preconditions

- The borrower already has a cross-chain collateral row of 100 whose `srcEid` and `destEid` are the current endpoint, which is the filter `borrowWithInterest` applies.
- A new borrow of 100 is applied to that row. The borrow index is unchanged at `1e18`, so the index ratio is 1.
- `distributeBorrowerLend` mints LEND equal to the borrowed amount it reads.

## Attack walkthrough

1. The handler loads the existing row and computes `100 + 100`.
2. `rows[index].principle` is set to 200 and written back.
3. `distributeBorrowerLend` calls `borrowWithInterest`, which sums 200.
4. 200 LEND is minted to the borrower.
5. The fixed handler mints 100 first and then stores principal 200.

## Diagrams

```mermaid
flowchart TD
    A["Existing principal is 100 at the current borrow index"] --> B["Handler adds a new borrow of 100"]
    B --> C["Principal is stored as 200"]
    C --> D["VULN distributeBorrowerLend reads that 200"]
    D --> E["Borrower is minted 200 LEND"]
    B --> F["Control mints on the pre-update principal"]
    F --> G["Borrower is minted 100 LEND and principal is then 200"]
```

## Impact

The borrower receives 100 LEND that did not accrue. The protocol mints 200 instead of 100 for the same borrow. The fixed order pays the 100 that was actually open and still records the new principal afterwards.

## Remediation

Call `distributeBorrowerLend` before `updateCrossChainCollateral` or `addCrossChainCollateral`, which is the order the Sherlock report asks for. `LendStorageFixed.handleBorrow` mints first.

## Fix

**Distribute borrower LEND before the new principal is stored.** `handleBorrowCrossChainRequest`
calls `distributeBorrowerLend` before it writes the updated collateral row, instead of after.
That is the only change: the storage layout, the interface and the `Exploit` are as before.

```diff
         bool found = rows.length > 0;
+        paid = distributeBorrowerLend(lToken, sender); // FIX: pay LEND on the principal open during the window, before the new borrow is stored
         if (found) {
             uint256 newPrincipleWithAmount = (rows[index].principle * INDEX) / rows[index].borrowIndex;
             rows[index].principle = newPrincipleWithAmount + amount;
             rows[index].borrowIndex = INDEX;
             collaterals[sender][lToken][index] = rows[index];
         }
-        // @> VULN: distributeBorrowerLend runs after the new principal is stored, so the reward includes principal that was not borrowed during this window
-        paid = distributeBorrowerLend(lToken, sender);
+        // FIX: distributeBorrowerLend moved above the principal update (Sherlock issue 773 mitigation)
     }
```

**Why it stops the exploit.** The overpayment comes from `borrowWithInterest` reading a row that
already holds the new borrow. With the fix it reads the row while it still holds the 100 that was
open, so 100 LEND is minted, and only then is the principal written as 200. The run's check that
it was paid 200 (`require(paid == OPEN + MORE)`) reverts with `reward on the new principal`, the
run is rolled back and no LEND is minted. Calling the patched handler for the same borrow outside
the exploit's checks pays 100 LEND and leaves a stored principal of 200.

**Provenance.** The mitigation in
[Sherlock issue 773](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/773):
distribute LEND first, then update the `crossChainCollaterals` mapping. The sponsor confirmed the
issue and Sherlock lists fix commit `8df0853` in `tenfinance/Lend-V2`, but that repository is not
public, so the shipped code could not be checked. The patch implements the recommendation in this
PoC's model of the handler.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58384-h-15-incorrect-distribution-of-lend-tokens-to-users-sherlock.sol](patch/src/test/58384-h-15-incorrect-distribution-of-lend-tokens-to-users-sherlock.sol);
[test/58384-h-15-incorrect-distribution-of-lend-tokens-to-users-sherlock_patch.sol](test/58384-h-15-incorrect-distribution-of-lend-tokens-to-users-sherlock_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reward_includes_the_new_principal` (control, original code) | PASS: 200 LEND minted on a principal of 100 open during the window |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `reward on the new principal`; 0 LEND minted, row still 100; the same borrow outside the exploit pays 100 LEND and stores 200 |
| `test_patched_repeatBorrowsPayOpenPrincipalAndRecordDebt` (functionality) | PASS: borrows of 50 then 25 on 100 pay 100 then 150 LEND, principal 150 then 175; a borrower with no open row is paid 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `LendStorage`. "Go to the fix" stops on the distribution call that now
runs before the row is updated.

## How to reproduce

```bash
cd 58384-h-15-incorrect-distribution-of-lend-tokens-to-users-sherlock_exp
forge test -vv
```

`test_exploit_reward_includes_the_new_principal` asserts 200 LEND minted. `test_control_distributes_before_the_new_principal` asserts 100 LEND minted and a stored principal of 200 afterwards. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58384-h-15-incorrect-distribution-of-lend-tokens-to-users-sherlock.md
- Sherlock judging issue 773: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/773
