# Regnum Aurum: a 1-wei repayOnBehalf forces Alice to owe 1210 instead of 1200

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/logic/fee-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66362-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g.md -->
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

This is AuditVault 66362, the same H-21 as the May 2025 Regnum Aurum review. Anyone can call `repayOnBehalf`. A 1-wei repayment writes accrued interest into raw principal. Alice borrowed 1000 at index 1.0. After a dust repayment at index 1.1 her raw balance is 1100, and at index 1.2 she owes 1210 instead of 1200.

## The vulnerable code

```solidity
uint256 interest = (raw * (usageIndex - positionIndex[user])) / RAY;
// @> VULN: a 1-wei repay writes all accrued interest into raw principal
rawBalance[user] = raw + interest;
positionIndex[user] = usageIndex;
```

## Root cause

The repayment capitalizes every unit of pending interest and does not subtract the 1 wei from the new principal. The next index delta is charged on 1100 rather than 1000.

## Preconditions

- Raw principal 1000 at index 1e27.
- The usage index moves 1.0 to 1.1 to 1.2.
- `repayOnBehalf` accepts a 1-wei payment from any caller.

## Attack walkthrough

1. Move the index to 1.1e27. Pending interest is 100.
2. Call `repayOnBehalf` for 1 wei. Debt stays 1100 and raw principal becomes 1100.
3. Move the index to 1.2e27. Debt becomes 1210.
4. Alice repays 1210. The control path with no dust repayment bills 1200.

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

Alice pays 10 RA more than the fair debt. The pool's RA balance increases by 1210 RA plus 1 wei.

## Remediation

Require a minimum repayment, or the borrower's approval, before `repayOnBehalf` may capitalize interest.

## Fix

**Require third-party repayments to cover at least 1% of the debt and credit them.** In
`repayOnBehalf`, a caller other than the borrower must now pay at least 1% of the position's debt,
and the payment is subtracted from the new principal. Two lines change in place; the storage
layout and the interface are as before.

```diff
     function repayOnBehalf(address user, uint256 amount) external {
         uint256 raw = rawBalance[user];
         uint256 interest = (raw * (usageIndex - positionIndex[user])) / RAY;
-        // @> VULN: a 1-wei repay writes all accrued interest into raw principal
-        rawBalance[user] = raw + interest;
+        if (msg.sender != user) require(amount >= (raw + interest) / 100, "min repay"); // FIX: a third party repays at least 1% of the debt
+        rawBalance[user] = raw + interest - amount; // FIX: the repayment is credited to the position
         positionIndex[user] = usageIndex;
         require(asset.transferFrom(msg.sender, address(this), amount), "dust");
     }
```

**Why it stops the exploit.** The attack needs a near-free call that turns Alice's 100 RA of
pending interest into principal. With the fix, the Exploit's 1-wei payment is below
1100 / 100 = 11 RA, so `repayOnBehalf` reverts with `min repay` before `rawBalance` is written.
The whole run rolls back. Alice's principal stays 1000 RA at index 1.0, and on the same index path
to 1.2 she owes and repays the fair 1200 RA, not 1210. A payment large enough to pass the check is
credited in full, so forcing a capitalization now costs the caller at least 1% of the debt and
lowers what Alice owes by that amount.

**Provenance.** Pashov's recommendation for H-21 is a minimum repaid amount or the owner's
approval. The next Pashov review of the same `LendingPool`
([August 2025, L-06](https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-08-12.md))
records what Regnum Aurum shipped: `repayOnBehalf` enforces a 1% minimum repayment when a third
party repays. The protocol's repository is private, so the code above is written from that
description. The model's `repayOnBehalf` also never credited the payment, so the patch subtracts
it from the new principal; without that, an accepted 1% payment would not reduce the debt. As in
the protocol, interest is still capitalized on repayment; the fix limits who can trigger it
cheaply.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66362-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g.sol](patch/src/test/66362-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g.sol);
[test/66362-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g_patch.sol](test/66362-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_dust_repay_forces_1210` (control, original code) | PASS: debt 1100 after the 1-wei repay, 1210 at index 1.2, fair debt 1200, pool took 1210 RA + 1 wei |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `min repay`; principal stays 1000 RA; at index 1.2 Alice owes and repays 1200 RA and keeps 10 of her 210 RA |
| `test_patched_repayOnBehalfStillWorks` (functionality) | PASS: a 10 RA third-party payment on 1100 RA of debt is rejected, 110 RA is accepted and the debt drops to 990 RA, the borrower's own 1 RA payment is accepted, `repay()` closes the position |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the minimum-repayment check that
rejects the 1-wei payment.

## How to reproduce

```bash
cd 66362-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66362-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- Reduced source: `test/66362-h-21-users-may-be-forced-to-pay-more-interest-pashov-audit-g.sol`
