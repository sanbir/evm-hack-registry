# LEND: cross-chain repayment wipes the borrower's same-chain debt

> **Vulnerability classes:** vuln/theft · vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — `repayBorrowInternal` and the `LendStorage` accounting helpers it touches are reproduced **verbatim** (the vulnerable line marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/782 -->

## Root cause

In [`Lend-V2/src/LayerZero/CoreRouter.sol`](https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CoreRouter.sol#L459-L504), `repayBorrowInternal` runs its `// Update same-chain borrow balances` block unconditionally — there is no `if (_isSameChain)` guard. When a cross-chain debt is repaid (`_isSameChain == false`), `borrowedAmount` is the cross-chain balance, yet the block still calls `removeBorrowBalance(borrower, _lToken)`, deleting the borrower's unrelated same-chain `borrowBalance` record for the same lToken. The vulnerable lines, reproduced verbatim:

```solidity
// Update same-chain borrow balances
if (repayAmountFinal == borrowedAmount) {
@>  lendStorage.removeBorrowBalance(borrower, _lToken);
    lendStorage.removeUserBorrowedAsset(borrower, _lToken);
} else {
    lendStorage.updateBorrowBalance(
        borrower, _lToken,
        borrowedAmount - repayAmountFinal,
        LTokenInterface(_lToken).borrowIndex()
    );
}
```

The same-chain loan and the cross-chain loan live in separate storage slots, but this block only ever addresses the same-chain `borrowBalance` mapping. So paying off the cross-chain leg silently erases the same-chain leg, and the same-chain lenders who funded it lose their money.

## Why it's exploitable here

Following the finding's vulnerability path with concrete numbers:

1. Alice owes a `100e18` same-chain loan (recorded in `borrowBalance[Alice][lToken]`) **and** a separate `30e18` cross-chain loan of the same lToken (recorded in the cross-chain records). The two debts occupy independent storage slots.
2. Alice (or a liquidator) calls `repayBorrow(..., _isSameChain = false)` to repay exactly the `30e18` cross-chain debt. Because `_isSameChain` is false, `borrowedAmount = borrowWithInterest() = 30e18`.
3. `LErc20Interface(_lToken).repayBorrow(30e18)` correctly reduces the on-chain borrows for the cross-chain loan — that part is fine.
4. Then, because `repayAmountFinal (30e18) == borrowedAmount (30e18)`, the unconditional block calls `removeBorrowBalance(Alice, lToken)`, deleting the untouched `100e18` same-chain record.
5. Alice paid `30e18` and had her `100e18` same-chain debt erased for free — a direct `100e18` loss to the same-chain lenders.

## Attack path

```mermaid
flowchart TD
  S0["Router approves the market"]
  S1["Market accrues interest first"]
  S2["Cross-chain debt repaid on-chain"]
  S3["Reset stale allowance"]
  S4["Cross-chain amount validated"]
  H["Same-chain 100e18 debt wiped — lenders lose funds"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3…`:

1. **L49** — Router approves the market: The router's safeApprove grants the lToken market an allowance so it can pull the repay underlying from the caller.
2. **L54** — Market accrues interest first: repayBorrowInternal first calls accrueInterest on the lToken so the debt is measured against the current borrow index.
3. **L58** — Cross-chain debt repaid on-chain: The router calls repayBorrow on the market, transferring 30e18 and correctly reducing the on-chain borrows for the cross-chain loan.
4. **L253** — Reset stale allowance: Inside _approveToken, any existing nonzero allowance is first reset to zero before the router re-approves the repay amount.
5. **L280** — Cross-chain amount validated: With _isSameChain false, borrowedAmount is the 30e18 cross-chain debt from borrowWithInterest, so this nonzero check passes.
6. **L296** — Same-chain debt wiped unconditionally: Root cause: with no if(_isSameChain) guard, this cross-chain repay calls removeBorrowBalance and deletes Alice's untouched 100e18 same-chain debt for free.

## Fix

**Update the same-chain borrow record only on same-chain repayments.** `repayBorrowInternal`
wraps the `// Update same-chain borrow balances` block in `if (_isSameChain)`. A cross-chain
repayment still pulls the funds and repays the market, but it no longer deletes or rewrites the
borrower's same-chain `borrowBalance`. Nothing else changes (no new state, same interface).

```diff
         require(LErc20Interface(_lToken).repayBorrow(repayAmountFinal) == 0, "Repay failed");
 
         // Update same-chain borrow balances
-        if (repayAmountFinal == borrowedAmount) {
-            lendStorage.removeBorrowBalance(borrower, _lToken); // @> VULN: runs for cross-chain repays too (no `if (_isSameChain)` guard) — deletes the borrower's untouched same-chain borrowBalance, erasing a debt that was never repaid
-            lendStorage.removeUserBorrowedAsset(borrower, _lToken);
-        } else {
-            lendStorage.updateBorrowBalance(
-                borrower, _lToken, borrowedAmount - repayAmountFinal, LTokenInterface(_lToken).borrowIndex()
-            );
+        if (_isSameChain) { // FIX: only a same-chain repayment touches the same-chain borrowBalance record
+            if (repayAmountFinal == borrowedAmount) {
+                lendStorage.removeBorrowBalance(borrower, _lToken);
+                lendStorage.removeUserBorrowedAsset(borrower, _lToken);
+            } else {
+                lendStorage.updateBorrowBalance(
+                    borrower, _lToken, borrowedAmount - repayAmountFinal, LTokenInterface(_lToken).borrowIndex()
+                );
+            }
         }
 
         // Emit RepaySuccess event
```

**Why it stops the exploit.** The attack repays Alice's 30e18 cross-chain debt with
`_isSameChain = false` and relies on the same-chain block running anyway. With the guard that
block is skipped: the market is still repaid 30e18 (total borrows 130e18 → 100e18), but Alice's
same-chain `borrowBalance` stays at 100e18. The PoC's own success check
`require(sameChainDebtAfter == 0)` then reverts with `same-chain debt not wiped`, the run is
rolled back and the same-chain lenders lose nothing. Same-chain repayments (`_isSameChain = true`)
run the block exactly as before.

**Provenance.** This is the mitigation from the Sherlock report
([issue #782](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/782)):
update same-chain borrow records only when `_isSameChain` is true. The sponsor marked the issue
fixed in a `tenfinance/Lend-V2` commit, but that repository is not public, so the shipped code
could not be compared. The report's sample diff also adds an unconditional
`removeUserBorrowedAsset` after the guarded block; the patch leaves it out, because on a full
cross-chain repay it would drop the lToken from the borrower's borrowed-asset list while the
same-chain debt is still owed. In the audited code the cross-chain repay path
(`CrossChainRouter._updateRepaymentState`) already maintains the cross-chain records and that list.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58385-lend-cross-chain-repayment-updates-same-chain-borrow-balances.sol](patch/src/test/58385-lend-cross-chain-repayment-updates-same-chain-borrow-balances.sol);
[test/58385-lend-cross-chain-repayment-updates-same-chain-borrow-balances_patch.sol](test/58385-lend-cross-chain-repayment-updates-same-chain-borrow-balances_patch.sol)
runs the same `Exploit` against it.

```bash
cd 58385-lend-cross-chain-repayment-updates-same-chain-borrow-balances_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_crossChainRepay_wipesSameChainDebt` (control, original code) | PASS: 30e18 cross-chain repay, same-chain debt 100e18 → 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `same-chain debt not wiped`; same-chain debt stays 100e18, nothing minted to the loss probe |
| `test_patched_crossChainRepayKeepsSameChainDebt` (same repay, without the PoC's final check) | PASS: market total borrows 130e18 → 100e18, same-chain debt still 100e18 |
| `test_patched_sameChainRepayStillUpdatesBalance` (functionality) | PASS: same-chain repay of 40e18 leaves 60e18; a max repay clears the record |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" shows the new `if (_isSameChain)` guard.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58385-lend-cross-chain-repayment-updates-same-chain-borrow-balances_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **repay only the 30e18 cross-chain debt and watch Alice's untouched 100e18 same-chain debt get wiped, so the same-chain lenders lose 100e18**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
