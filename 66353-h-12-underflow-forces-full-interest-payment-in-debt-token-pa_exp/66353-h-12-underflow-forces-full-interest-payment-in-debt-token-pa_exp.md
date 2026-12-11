# Regnum Aurum: DebtToken.burn reverts a 50 interest payment and forces the full 100

> **Vulnerability classes:** `vuln/arithmetic/underflow` · `vuln/dos/griefing`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66353-h-12-underflow-forces-full-interest-payment-in-debt-token-pa.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A 50-token interest payment reverts. The borrower must pay the full 100 accrued interest |
| **Vulnerable contract** | `DebtToken.burn` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Unchecked subtraction of accrued interest |

## TL;DR

AuditVault 66353 is the same H-12. `burn` subtracts accrued interest from the payment before checking which is larger. A 50 payment against 100 interest reverts. Only a payment of the full 100 succeeds. The fixed token accepts 50 and leaves 50 interest.

## The vulnerable code

```solidity
// @> VULN: amount - accrued interest underflows when the payment is partial
uint256 amountAfterPaidInterest = amount - scaledBalanceIncrease;
```

## Root cause

The partial-payment `else` branch is placed after an unchecked subtraction, so Solidity 0.8 never reaches it.

## Preconditions

- `scaledBalance` is 1000 and `scaledBalanceIncrease` is 100.
- The caller burns 50.

## Attack walkthrough

1. `burn(50)` reverts. Interest stays 100 and no tokens move.
2. `burn(100)` clears the interest.
3. The contract balance is 100. Principal is unchanged.

## Diagrams

```mermaid
flowchart TD
    A["Principal 1000 and accrued interest 100"] --> B["Borrower calls burn with 50"]
    B --> C["VULN subtracts 100 from 50 and reverts"]
    C --> D["Interest is still 100"]
    D --> E["burn of 100 clears the interest"]
    E --> F["Borrower paid 100. The fixed burn would have taken 50"]
```

## Impact

Partial interest payments are impossible. The borrower pays 100 to clear interest that a checked burn would reduce by 50.

## Remediation

Branch on `amount > scaledBalanceIncrease` before any subtraction.

## Fix

**Compare the payment with accrued interest before subtracting it.** `burn` checks
`amount > scaledBalanceIncrease` first and computes `amount - scaledBalanceIncrease` only inside
that branch. The existing `else` branch, which lowers the interest by the payment, becomes
reachable. Nothing else changes: same storage layout, same interface, same line count.

```diff
     function burn(uint256 amount) external {
         require(asset.transferFrom(msg.sender, address(this), amount), "pay");
-        // @> VULN: amount - accrued interest underflows when the payment is partial
-        uint256 amountAfterPaidInterest = amount - scaledBalanceIncrease;
-        if (amountAfterPaidInterest > 0) {
+        // FIX: compare with the accrued interest first; subtract only when the payment exceeds it
+        if (amount > scaledBalanceIncrease) {
+            uint256 amountAfterPaidInterest = amount - scaledBalanceIncrease;
             scaledBalanceIncrease = 0;
             scaledBalance -= amountAfterPaidInterest;
             burnedPrincipal += amountAfterPaidInterest;
```

**Why it stops the exploit.** The harm is that a 50 payment against 100 of accrued interest
reverts on `50 - 100`, so the borrower can only clear interest by paying all 100. With the fix,
`50 > 100` is false, the subtraction is skipped and the `else` branch lowers
`scaledBalanceIncrease` from 100 to 50; principal stays 1000. The PoC script then still tries
to pay another 100, but only 50 of its approval and balance is left, so that `transferFrom`
reverts with `Panic(0x11)` and the whole run rolls back: `DebtToken` holds 0 and the borrower
keeps its 100. A borrower paying 50 on the patched contract is charged exactly 50.

**Provenance.** Pashov Audit Group's recommendation for H-12 (Regnum Aurum review, 2025-05-06):
check whether the payment exceeds the accrued interest before subtracting. No fix commit could
be checked: the report is no longer in `pashov/audits` and the protocol's repository is private.
The recommendation's sample code sets `scaledBalanceIncrease = 0` before computing
`amount - scaledBalanceIncrease`, so taken literally it would burn the whole payment as
principal. The patch keeps the intent and subtracts before zeroing, the order the original code
already used.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66353-h-12-underflow-forces-full-interest-payment-in-debt-token-pa.sol](patch/src/test/66353-h-12-underflow-forces-full-interest-payment-in-debt-token-pa.sol);
[test/66353-h-12-underflow-forces-full-interest-payment-in-debt-token-pa_patch.sol](test/66353-h-12-underflow-forces-full-interest-payment-in-debt-token-pa_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_partial_interest_payment_reverts` (control, original code) | PASS: the 50 payment reverts, interest stays 100, only a 100 payment clears it |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `Panic(0x11)` on the second payment; `DebtToken` holds 0, borrower keeps 100; a separate 50 payment lowers interest to 50 and charges exactly 50 |
| `test_patched_partialExactAndPrincipalRepayment` (functionality) | PASS: 50 → interest 50; another 50 → interest 0; 30 → principal 970; a single 150 payment → interest 0, principal 950 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `burn`. "Go to the fix" stops on the comparison that now sends the
50 payment to the `else` branch.

## How to reproduce

```bash
cd 66353-h-12-underflow-forces-full-interest-payment-in-debt-token-pa_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66353-h-12-underflow-forces-full-interest-payment-in-debt-token-pa.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- Reduced source: `test/66353-h-12-underflow-forces-full-interest-payment-in-debt-token-pa.sol`
