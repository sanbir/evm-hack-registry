# Regnum Aurum: a 1-wei repayOnBehalf forces Alice to owe 1210 instead of 1200

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/logic/fee-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66183-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice pays 1210 RA. The fair debt is 1200 RA. The pool takes 10 RA extra plus the 1 wei |
| **Vulnerable contract** | `LendingPool.repayOnBehalf` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Dust repayment capitalizes accrued interest into raw principal |

## TL;DR

Anyone can call `repayOnBehalf`. A 1-wei repayment writes all accrued interest into the borrower's raw principal and does not reduce the debt. Alice borrowed 1000 at usage index 1.0. After the index reaches 1.1 the dust call sets her raw balance to 1100. When the index reaches 1.2 she owes 1210. With no dust repayment the same path bills 1200.

## Background

Pashov Audit Group's May 2025 Regnum Aurum review, H-21. Debt is `raw + raw * (usageIndex - positionIndex) / 1e27`. The finding's pasted `calculateInsuranceFee` block does not produce this arithmetic. The synthetic follows the published `repayOnBehalf` example.

## The vulnerable code

```solidity
uint256 interest = (raw * (usageIndex - positionIndex[user])) / RAY;
// @> VULN: a 1-wei repay writes all accrued interest into raw principal
rawBalance[user] = raw + interest;
positionIndex[user] = usageIndex;
```

The 1 wei is pulled from the caller and is not subtracted from `rawBalance`. Debt before the call is 1100. Debt after the call is still 1100, now sitting entirely in principal.

## Root cause

A partial repayment replaces the scaled position with fully capitalized interest. Later index growth is charged on that larger raw balance.

## Preconditions

- Alice's raw balance is 1000 and her position index is 1e27.
- The usage index can move to 1.1e27, then to 1.2e27.
- `repayOnBehalf` is callable by anyone for 1 wei.

## Attack walkthrough

1. Accrue the index to 1.1e27. Pending interest is 100.
2. Repay 1 wei on Alice's behalf. Raw principal becomes 1100. The debt is unchanged.
3. Accrue the index to 1.2e27. Interest on 1100 is 110, so the debt is 1210.
4. Alice repays 1210. The fair bill is 1200.

## Diagrams

```mermaid
flowchart TD
    A["Alice raw principal is 1000 at index 1.0"] --> B["Index moves to 1.1 and pending interest is 100"]
    B --> C["Attacker calls repayOnBehalf for 1 wei"]
    C --> D["VULN writes the 100 interest into raw principal"]
    D --> E["Index moves to 1.2"]
    E --> F["Alice owes 1210 and the fair debt is 1200"]
```

## Impact

Alice pays 10 RA more than the unmanipulated debt. The lending pool receives 1210 RA plus the attacker's 1 wei. A minimum repayment, or requiring the borrower's approval, leaves the raw principal at 1000 and the final debt at 1200.

## Remediation

Reject repayments below a minimum, or require the position owner to approve `repayOnBehalf`. Do not capitalize unpaid interest into raw principal on a dust payment.

## Fix

**Require third-party repayments to cover at least 1% of the debt.** `repayOnBehalf` now
rejects a payment from anyone other than the borrower that is below 1% of the borrower's current
debt, and subtracts the repaid amount from the capitalized debt it stores as the new principal.
The storage layout, the interface and every other function are unchanged.

```diff
     function repayOnBehalf(address user, uint256 amount) external {
         uint256 raw = rawBalance[user];
         uint256 interest = (raw * (usageIndex - positionIndex[user])) / RAY;
-        // @> VULN: a 1-wei repay writes all accrued interest into raw principal
-        rawBalance[user] = raw + interest;
+        if (msg.sender != user) require(amount >= (raw + interest) / 100, "min repay"); // FIX: third parties repay >= 1% of the debt
+        rawBalance[user] = raw + interest - amount; // FIX: the repayment is credited against the capitalized debt
         positionIndex[user] = usageIndex;
         require(asset.transferFrom(msg.sender, address(this), amount), "dust");
     }
```

**Why it stops the exploit.** The attack needs a near-free call that rewrites Alice's position.
At index 1.1 her debt is 1100 RA, so a third party must now repay at least 11 RA; the attacker's
1 wei fails with `min repay` and `run()` reverts. Alice's raw balance stays 1000 at position index
1e27, so the same index path (1.0 → 1.1 → 1.2) bills her the fair 1200 RA instead of 1210. Moving
her position now costs the caller at least 1% of her debt, and that payment is credited to her.

**Provenance.** The finding recommends a minimum repayment or the borrower's approval. Regnum
Aurum shipped the minimum: Pashov's follow-up review of the protocol
([2025-08-12, L-06](https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-08-12.md))
describes `repayOnBehalf(...)` as enforcing a 1% minimum repayment that applies only when a third
party repays. The contracts repository is private, so the check is written from that description.
This PoC's model of `repayOnBehalf` also never subtracted the repaid amount from `rawBalance`; with
a real minimum that would make every honest repayment disappear, so the patched line credits it, as
the finding's description of the pool (the raw balance is recalculated after part of the debt is
repaid) implies. The May 2025 report linked under Sources is no longer in the pashov/audits
repository.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66183-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g.sol](patch/src/test/66183-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g.sol);
[test/66183-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g_patch.sol](test/66183-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g_patch.sol)
runs the same `Exploit` against it.

```bash
cd 66183-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_dust_repay_forces_1210` (control, original code) | PASS: debt stays 1100 after the 1-wei repay, Alice owes 1210 against a fair 1200, pool takes 1210 RA + 1 wei |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `min repay`; raw balance 1000, index 1e27; at index 1.2 Alice owes and pays 1200 and keeps 10 RA |
| `test_patched_thirdPartyRepayReducesDebt` (functionality) | PASS: a helper repays 100 RA at index 1.1, the debt falls from 1100 to 1000, then Alice closes the position |
| `test_patched_minimumAppliesOnlyToThirdParties` (functionality) | PASS: a third party's 11 RA − 1 wei reverts, exactly 11 RA (1% of 1100) is accepted; the borrower may repay 1 RA of their own debt |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the minimum-repayment check that
rejects the 1-wei payment.

## How to reproduce

```bash
cd 66183-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g_exp
forge test -vv
```

`test_exploit_dust_repay_forces_1210` asserts the 1210 bill. `test_control_without_dust_repay_debt_is_1200` asserts the fair bill. `test_control_minimum_repay_rejects_one_wei` asserts a minimum-size guard.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66183-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- Reduced source: this folder's `test/66183-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g.sol`. The review path 404s; the arithmetic is the finding's own numerical example.
