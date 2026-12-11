# Lend: cross-chain repayment updates the wrong borrow balance

> **Vulnerability classes:** vuln/logic · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable `repayBorrowInternal` body is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CrossChainRouter.sol#L368 -->

## Root cause

A cross-chain repayment flows through `CoreRouter.repayBorrowInternal()`. It correctly *reads* the debt from the cross-chain accounting (`borrowWithInterest`) when `_isSameChain == false`, but then it updates the **same-chain** borrow-balance slot instead of the cross-chain `crossChainBorrow`/`crossChainCollateral` records. The vulnerable function is reproduced verbatim:

```solidity
function repayBorrowInternal(
    address borrower,
    address liquidator,
    uint256 _amount,
    address _lToken,
    bool _isSameChain
) internal {
    address _token = lendStorage.lTokenToUnderlying(_lToken);
    LTokenInterface(_lToken).accrueInterest();
    uint256 borrowedAmount;
    if (_isSameChain) {
        borrowedAmount = lendStorage.borrowWithInterestSame(borrower, _lToken);
    } else {
        borrowedAmount = lendStorage.borrowWithInterest(borrower, _lToken);
    }
    require(borrowedAmount > 0, "Borrowed amount is 0");
    uint256 repayAmountFinal = _amount == type(uint256).max ? borrowedAmount : _amount;
    IERC20(_token).safeTransferFrom(liquidator, address(this), repayAmountFinal);
    // ... repay on the lToken ...
@>  lendStorage.updateBorrowBalance(borrower, _lToken, ...); // updates the SAME-CHAIN borrow slot even when _isSameChain == false
}
```

Because the same-chain slot is written for a cross-chain repay, the cross-chain debt record is never cleared — the borrower's paid-off cross-chain debt lingers, and an unrelated same-chain balance is corrupted.

## Why it's exploitable here

1. A borrower has an outstanding cross-chain borrow tracked in `crossChainBorrow`.
2. `repayCrossChainBorrow` → `repayBorrowInternal(_isSameChain = false)` reads the correct cross-chain debt and pulls the repayment.
3. The update writes the **same-chain** borrow slot rather than the cross-chain record, so the cross-chain debt is left intact and a same-chain slot is wrongly mutated.
4. Accounting diverges from reality — the repaid cross-chain debt can be repaid/settled again and the same-chain record is corrupted.

## Attack path

```mermaid
flowchart TD
  S0["SafeERC20 pulls repay funds"]
  S1["Underlying tokens transferred in"]
  S2["One router for both repays"]
  S3["Same-chain slot holds real debt"]
  S4["Cross-chain debt resolved as target"]
  H["Wrong borrow slot updated — cross-chain debt persists"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3…`:

1. **L73** — SafeERC20 pulls repay funds: CoreRouter routes the cross-chain repayment through `SafeERC20.safeTransferFrom`, pulling the repay amount from the liquidator.
2. **L74** — Underlying tokens transferred in: `token.transferFrom` moves the full cross-chain debt from the liquidator to CoreRouter so the repay can settle.
3. **L232** — One router for both repays: CoreRouter funnels same-chain `repayBorrow` and cross-chain `repayCrossChainLiquidation` into the same internal path.
4. **L245** — Same-chain slot holds real debt: `repayBorrow` is the same-chain entry that legitimately owns the borrow-balance slot — the very slot the vulnerable update writes.
5. **L277** — Cross-chain debt resolved as target: Inside `repayBorrowInternal`, `borrowedAmount` is read from the cross-chain debt via `borrowWithInterest`.
6. **L301** — Wrong borrow slot updated: Root cause: a cross-chain repay (`_isSameChain == false`) settles the cross-chain debt but writes the same-chain borrow slot, leaving the cross-chain record uncleared.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58393-lend-cross-chain-repayment-updates-the-wrong-borrow-balance_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **a cross-chain repayment leaves the cross-chain debt uncleared while corrupting the same-chain balance**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Update the same-chain borrow balance only on a same-chain repay.** `repayBorrowInternal()`
wraps its `borrowBalance` update in `if (_isSameChain)`. A cross-chain repay still reads the
cross-chain debt, pulls the repayment and repays the lToken; it just no longer deletes or
overwrites the borrower's same-chain borrow slot. Nothing else changes: no storage, interface
or other function is touched.

```diff
         // Update same-chain borrow balances
-        if (repayAmountFinal == borrowedAmount) {
-            lendStorage.removeBorrowBalance(borrower, _lToken); // @> VULN: cross-chain repay (_isSameChain==false) wipes the SAME-CHAIN borrow slot
-            lendStorage.removeUserBorrowedAsset(borrower, _lToken);
-        } else {
-            lendStorage.updateBorrowBalance(
-                borrower, _lToken, borrowedAmount - repayAmountFinal, LTokenInterface(_lToken).borrowIndex()
-            );
+        // FIX: only a same-chain repay owns the borrowBalance slot. A cross-chain repay's record
+        // (crossChainBorrows / crossChainCollaterals) is updated by the CrossChainRouter
+        // (_updateRepaymentState) after this call returns, so leave the same-chain slot alone.
+        if (_isSameChain) {
+            if (repayAmountFinal == borrowedAmount) {
+                lendStorage.removeBorrowBalance(borrower, _lToken);
+                lendStorage.removeUserBorrowedAsset(borrower, _lToken);
+            } else {
+                lendStorage.updateBorrowBalance(
+                    borrower, _lToken, borrowedAmount - repayAmountFinal, LTokenInterface(_lToken).borrowIndex()
+                );
+            }
         }
```

**Why it stops the exploit.** The PoC's borrower owes 100 UND same-chain and 100 UND
cross-chain. The cross-chain repay (`repayCrossChainLiquidation`, `_isSameChain == false`)
settles the 100 UND cross-chain debt; on the original code it then hit
`removeBorrowBalance` and wiped the 100 UND same-chain debt. With the fix that branch is
skipped, `borrowWithInterestSame` still returns 100 UND after the repay, the Exploit's own
check `sameChainDebtAfter == 0` fails, and `run()` reverts with `same-chain debt not erased`.
Nothing is booked on the harm probe. Same-chain repays (`repayBorrow`) update the slot as
before.

**Provenance.** This is the mitigation in the Sherlock finding
([H-24, issue #964](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/964)):
do not update the borrow balance in `repayBorrowInternal()` when `_isSameChain == false`,
because `CrossChainRouter._updateRepaymentState()` updates the cross-chain record afterwards.
The sponsor confirmed the issue and linked a fix commit in `tenfinance/Lend-V2`, but that
repository is not public, so the patch implements the recommendation. The PoC's model has no
`CrossChainRouter`, so the cross-chain record itself is not updated here; the patch only removes
the corruption of the same-chain slot.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58393-lend-cross-chain-repayment-updates-the-wrong-borrow-balance.sol](patch/src/test/58393-lend-cross-chain-repayment-updates-the-wrong-borrow-balance.sol);
[test/58393-lend-cross-chain-repayment-updates-the-wrong-borrow-balance_patch.sol](test/58393-lend-cross-chain-repayment-updates-the-wrong-borrow-balance_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `testFinding58393` (control, original code) | PASS: same-chain debt 100 UND before the cross-chain repay, 0 after; 100 UND booked on the harm probe |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `same-chain debt not erased`; nothing erased, harm probe holds 0 |
| `test_patched_crossChainRepayKeepsSameChainDebt` (attack steps without the final check) | PASS: 100 UND cross-chain repayment reaches the lToken; same-chain debt stays 100 UND |
| `test_patched_sameChainRepayStillUpdatesBalance` (same-chain repay still works) | PASS: repaying 40 UND leaves 60 UND; repaying the rest clears the slot |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed CoreRouter. "Go to the fix" stops on the `if (_isSameChain)` check
that skips the same-chain slot update.
