# Cedro — repay mints ceTokens the health factor never sees

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/incorrect-state-transition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37520-minted-cetokens-not-added-to-users-list-if-minted-using-repa.md -->
<!-- date: 2024-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Cedro Finance |
| **Finding** | Zokyo, AuditVault 37520 |
| **Vulnerable code** | `Core.repay` |
| **Harm** | Liquidator seizes 100 COLL. The borrower had 50 ceTokens that would have made 150 collateral against 120 debt. Those ceTokens were never added to the user list. |
| **Chain** | local synthetic |

## TL;DR

`repay` lets a user pay more than the debt. The extra amount mints ceTokens. It does not call `_addToken`, so `users[user]` does not contain the new id. `healthFactor` only sums ids on that list. After the overpayment the borrower still has 100 listed COLL plus 50 invisible ceTokens, then borrows 120. The protocol sees 100 against 120 and liquidates. Counting the ceTokens would show 150 against 120, and the liquidation would revert.

## The vulnerable code

```solidity
function repay(uint256 payment) external {
    uint256 owed = debt[msg.sender];
    uint256 pay = payment > owed ? owed : payment;
    debt[msg.sender] = owed - pay;
    uint256 excess = payment - pay;
    if (excess != 0) {
        // @> VULN: ceTokens minted by repay are not pushed onto users[user]
        balance[msg.sender][CE_ID] += excess;
    }
}

function healthFactor(address user) public view returns (uint256 collValue, uint256 debt_) {
    debt_ = debt[user];
    uint256 len = _users[user].length;
    for (uint256 i; i < len; ++i) {
        collValue += balance[user][_users[user][i]];
    }
}
```

A normal `deposit` both credits the balance and calls `_addToken`. The report's fix is the same call on the repay path. The control does that. Health then returns 150, and `liquidate` reverts. The borrower keeps the 100 COLL.

## Root cause

Collateral that counts is not "every ceToken balance". It is "every id stored in `users[user]`". Repay updates the balance mapping and skips the list. Later reads of health, borrow limits, and liquidation all walk the list, so the minted ceTokens are invisible. The position is judged on the old collateral only.

## Preconditions

The borrower has posted 100 COLL, which is on the list, and owes 200. They call `repay` with 250. They then borrow 120. Liquidation fires when listed collateral is strictly below debt. No admin key is required. `repay` is external.

## Attack walkthrough

1. The borrower deposits 100 COLL. Token id 1 is pushed onto their list.
2. They borrow 200.
3. They repay 250. 200 clears the debt. The extra 50 mints ceToken id 2. The list length stays 1.
4. They borrow 120. True collateral is 150. Listed collateral is 100.
5. `healthFactor` loops the list, adds 100, and does not see the 50.
6. 100 is below 120, so `liquidate` transfers the 100 COLL to the caller.
7. The 50 ceTokens are still on the account and still off the list. The debt is wiped by the liquidation, not by a repayment.

The fixed `repay` pushes id 2. The same 120 borrow then has health 150. Liquidation reverts. The liquidator receives nothing.

## Diagrams

```mermaid
flowchart TD
    A["Borrower posts 100 COLL and owes 200"] --> B["repay of 250 clears the debt"]
    B --> C["VULN: 50 ceTokens are minted and not added to the user list"]
    C --> D["Borrower draws 120 more"]
    D --> E["healthFactor sums only the listed 100"]
    E --> F["100 is below 120 so liquidation seizes the 100 COLL"]
```

## Impact

The liquidator receives the borrower's 100 COLL. The borrower is solvent if the 50 ceTokens count: 150 collateral against 120 debt. They are liquidated because the protocol cannot see that collateral. The ceTokens remain, but they did not protect the position they were minted to support.

## Remediation

Call `_addToken(msg.sender, CE_ID)` in the same branch that mints ceTokens from a repay overpayment. `healthFactor` should then include that balance before a borrow or a liquidation is allowed.

## Fix

**List the ceToken id when repay mints ceTokens from an overpayment.** `Core.repay` calls
`_addToken(msg.sender, CE_ID)` in the branch that mints ceTokens for the excess, the same call
`deposit` makes for collateral. The call replaces the VULN comment line, so no line moves. The
storage layout and the interface are unchanged.

```diff
         debt[msg.sender] = owed - pay;
         uint256 excess = payment - pay;
         if (excess != 0) {
-            // @> VULN: ceTokens minted by repay are not pushed onto users[user]
+            _addToken(msg.sender, CE_ID); // FIX: list the ceToken id so healthFactor counts it
             balance[msg.sender][CE_ID] += excess;
         }
     }
```

**Why it stops the exploit.** The attack needs the 50 ceTokens from the 250 repay to stay off
`users[user]`. With the fix the borrower's list holds id 1 (100 COLL) and id 2 (50 ceTokens). The
run's check that the list length is still 1 reverts with `ceToken id was listed`, the whole run
is rolled back, the liquidator holds 0 COLL and the borrower keeps 100 COLL. Rebuilding the same
position on the patched `Core` (deposit 100, borrow 200, repay 250, borrow 120), `healthFactor`
returns 150 collateral against 120 debt and `liquidate` reverts with `Healthy`.

**Provenance.** Zokyo's recommendation for this finding
([report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-03-19-Cedro%20Finance.md)):
add the ceToken with `_addToken(...)` when `repay(...)` mints ceTokens. The report marks the
finding Resolved but gives no fix commit, and no public Cedro source with the fix was found. The
patch is the same change as the PoC's own `CoreFixed` control; there the call follows the balance
update, here it precedes it, which makes no difference.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37520-minted-cetokens-not-added-to-users-list-if-minted-using-repa.sol](patch/src/test/37520-minted-cetokens-not-added-to-users-list-if-minted-using-repa.sol);
[test/37520-minted-cetokens-not-added-to-users-list-if-minted-using-repa_patch.sol](test/37520-minted-cetokens-not-added-to-users-list-if-minted-using-repa_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unlisted_cetokens_let_a_healthy_user_be_liquidated` (control, original code) | PASS: liquidator seizes 100 COLL; 50 ceTokens left unlisted |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ceToken id was listed`; liquidator 0 COLL, borrower keeps 100; rebuilt position reads 150 vs 120 and `liquidate` reverts with `Healthy` |
| `test_patched_repayListsCeTokenOnce` (functionality) | PASS: partial and exact repays clear debt and mint nothing; two overpayments mint 5 + 7 ceTokens and list `CE_ID` once (health 112); a 113 debt is still liquidated |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `_addToken` call in `repay`.

## How to reproduce

```bash
cd 37520-minted-cetokens-not-added-to-users-list-if-minted-using-repa_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/37520-minted-cetokens-not-added-to-users-list-if-minted-using-repa.md
- Zokyo report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-03-19-Cedro%20Finance.md
