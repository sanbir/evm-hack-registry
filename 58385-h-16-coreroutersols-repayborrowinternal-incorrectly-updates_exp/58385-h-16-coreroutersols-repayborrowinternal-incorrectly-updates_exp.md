# LEND: a cross-chain repayment erases a same-chain debt of 1,000

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/access-control/missing-auth`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58385-h-16-coreroutersols-repayborrowinternal-incorrectly-updates.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Repaying a 100-token cross-chain loan deletes a 1,000-token same-chain debt. The borrower keeps the 1,000. Lenders have no record left to collect |
| **Vulnerable contract** | `CoreRouter.repayBorrowInternal` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the borrower) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | The same-chain balance update is not guarded by `_isSameChain` |

## TL;DR

`repayBorrowInternal` computes `borrowedAmount` from the cross-chain record when `_isSameChain` is false, repays that record, and then still runs the block that updates same-chain debt. A repayment of 100 equals the cross-chain borrowed amount, so `delete sameChainDebt` removes a separate 1,000 loan. The borrower keeps those 1,000 tokens. The fixed path, which skips the same-chain write, leaves the 1,000 debt in place.

## The vulnerable code

```solidity
if (!_isSameChain) {
    crossChainDebt[borrower] = borrowedAmount - repayAmountFinal;
}
if (repayAmountFinal == borrowedAmount) {
    delete sameChainDebt[borrower]; // @> VULN: this delete runs even when _isSameChain is false
    delete borrowedAsset[borrower];
}
```

```diff
- if (repayAmountFinal == borrowedAmount) {
-     delete sameChainDebt[borrower];
-     delete borrowedAsset[borrower];
- }
+ if (_isSameChain && repayAmountFinal == borrowedAmount) {
+     delete sameChainDebt[borrower];
+     delete borrowedAsset[borrower];
+ }
```

## Root cause

Same-chain and cross-chain debts are different storage slots, but the cleanup after a repayment always writes the same-chain slot. Equality is tested against the cross-chain amount, so a full cross-chain repay looks like a full same-chain repay.

## Preconditions

- The borrower has a same-chain debt of 1,000 and has received those tokens.
- The borrower has a separate cross-chain debt of 100 and has received those tokens.
- The caller repays exactly 100 with `_isSameChain == false`.

## Attack walkthrough

1. `borrow` records same-chain debt of 1,000 and sends 1,000 tokens.
2. `borrowForCrossChain` records 100 and sends 100 tokens.
3. `repayBorrow(..., false)` pays 100 back.
4. `delete sameChainDebt` runs because 100 equals the cross-chain borrowed amount.
5. The borrower still holds the 1,000 same-chain proceeds.
6. Recorded same-chain debt is 0. The pool holds 1,000 and cannot collect the erased loan.

## Diagrams

```mermaid
flowchart TD
    A["Same-chain debt 1000 and cross-chain debt 100"] --> B["Borrower repays 100 with isSameChain false"]
    B --> C["Cross-chain record is reduced to 0"]
    C --> D["VULN delete sameChainDebt runs because the amounts match"]
    D --> E["Same-chain debt is 0"]
    E --> F["Borrower keeps 1000 tokens. Lenders have no record"]
```

## Impact

Lenders who funded the 1,000 same-chain loan lose that claim. The borrower keeps the tokens. One cross-chain repayment was enough. The control repayment leaves `sameChainDebt` at 1,000.

## Fix

**Update the same-chain borrow record only on a same-chain repay.** Both branches of the
"Update same-chain borrow balances" block in `repayBorrowInternal` now require `_isSameChain`:
the full-repay branch (`delete sameChainDebt`, `delete borrowedAsset`) and the partial-repay
branch. A cross-chain repay reduces `crossChainDebt` and nothing else. Storage layout and the
external interface are unchanged, and no line numbers move.

```diff
         if (!_isSameChain) {
             crossChainDebt[borrower] = borrowedAmount - repayAmountFinal;
         }
-        // Update same-chain borrow balances
-        if (repayAmountFinal == borrowedAmount) {
-            delete sameChainDebt[borrower]; // @> VULN: this delete runs even when _isSameChain is false
+        // Update same-chain borrow balances, but only when a same-chain debt was repaid
+        if (_isSameChain && repayAmountFinal == borrowedAmount) {
+            delete sameChainDebt[borrower];
             delete borrowedAsset[borrower];
-            // FIX: if (_isSameChain) { delete sameChainDebt[borrower]; delete borrowedAsset[borrower]; }
-        } else {
+            // FIX: a cross-chain repay (_isSameChain false) skips both branches; sameChainDebt is untouched
+        } else if (_isSameChain) {
             sameChainDebt[borrower] = borrowedAmount - repayAmountFinal;
         }
     }
```

**Why it stops the exploit.** The attack relies on the 100 cross-chain repayment matching the
cross-chain borrowed amount, which used to send execution into `delete sameChainDebt`. With
`_isSameChain` false, neither branch runs now: `crossChainDebt` drops to 0, `sameChainDebt`
stays 1,000 and `borrowedAsset` stays true. The exploit's own check `require(sameDebt == 0)`
fails with `same-chain debt was kept` and the whole run is rolled back, so the borrower keeps
0 tokens instead of 1,000. Run step by step against the patched router, the borrower holds
the 1,000 but still owes it, and repaying it with `_isSameChain` true returns the pool to 2,000.

**Provenance.** The fix is the mitigation from Sherlock issue
[#782](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/782):
update the same-chain records only when `_isSameChain` is true. The issue is labelled
Sponsor Confirmed / Will Fix, and Sherlock links a fix commit in `tenfinance/Lend-V2`
(`8df0853`), but that repository is not public, so the shipped code could not be checked.
The guard is written as `_isSameChain && …` plus `else if (_isSameChain)`, which is the
same as wrapping the block in `if (_isSameChain)` and keeps the line numbers. The diff in
"The vulnerable code" above guards only the delete branch; that leaves the `else` branch
writing `sameChainDebt = borrowedAmount - repayAmountFinal` on a partial cross-chain repay,
which would still overwrite the same-chain debt, so the patch guards both branches.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58385-h-16-coreroutersols-repayborrowinternal-incorrectly-updates.sol](patch/src/test/58385-h-16-coreroutersols-repayborrowinternal-incorrectly-updates.sol);
[test/58385-h-16-coreroutersols-repayborrowinternal-incorrectly-updates_patch.sol](test/58385-h-16-coreroutersols-repayborrowinternal-incorrectly-updates_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_cross_chain_repay_erases_same_chain_debt` (control, original code) | PASS: borrower keeps 1,000, `sameChainDebt` 0, pool holds 1,000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `same-chain debt was kept`; replayed step by step, `sameChainDebt` stays 1,000 after the 100 cross-chain repay and is repaid in full afterwards |
| `test_patched_repaymentsUpdateTheRightRecord` (functionality) | PASS: partial cross-chain repay 100 → 70 leaves same-chain 1,000; same-chain repays 1,000 → 600 → 0 clear `borrowedAsset`; pool back to 2,000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" stops on the guarded branch that a
cross-chain repay no longer enters.

## How to reproduce

```bash
cd 58385-h-16-coreroutersols-repayborrowinternal-incorrectly-updates_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58385-h-16-coreroutersols-repayborrowinternal-incorrectly-updates.md
- Sherlock judging issue 782: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/782
- `CoreRouter.repayBorrowInternal`: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CoreRouter.sol#L459
