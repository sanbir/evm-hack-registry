# Altr: a documented 4% grace fee charges 4,000 on a 1,000 debt

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/arithmetic/precision-loss

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/60243-inconsistent-use-of-basis-points-leading-to-enormous-fees-qu.md -->
<!-- date: 2024-06 -->


`PRECISION` is 10,000 and `MAX_REPAY_GRACE_FEE` is `4 * PRECISION`. The comments treat that cap as 4%. `repay` computes `platformFee += (totalPayable * repayGraceFee) / PRECISION`. On a 1,000 debt that is `1000 * 40000 / 10000 = 4000`, four times the debt, instead of the 40 a basis-point 4% would charge.

```solidity
uint256 public constant PRECISION = 10000;
uint256 public constant MAX_REPAY_GRACE_FEE = 4 * PRECISION;
platformFee += (totalPayable * repayGraceFee) / PRECISION; // @> VULN
```

## Diagrams

```mermaid
flowchart TD
    A["Grace fee is set to 4 times PRECISION"] --> B["Borrower repays a 1,000 debt"]
    B --> C["Fee is computed as debt times 40000 divided by 10000"]
    C --> D["4,000 is pulled to the fee recipient"]
    D --> E["1,000 principal is paid to the lender"]
    E --> F["Borrower paid 3,960 more than a 4 percent fee"]
```

## Impact

The fee recipient receives 4,000. The lender receives the 1,000 principal. A fee stored as 400 basis points, with the same division, charges 40. The excess is 3,960.

## PoC

```bash
cd 60243-inconsistent-use-of-basis-points-leading-to-enormous-fees-qu_exp
forge test -vv
```

## Fix

**Store the grace-fee cap in basis points: 400 for 4%.** `MAX_REPAY_GRACE_FEE` becomes 400
instead of `4 * PRECISION`, so with `PRECISION` = 10,000 = 100% the cap is 4%. `repay` keeps its
formula `totalPayable * repayGraceFee / PRECISION`. Nothing else changes: the storage layout,
the interface and `PRECISION` are as before; only the comments that described the old 4x fee
are updated. This is the fix Altr shipped
([commit 34a671e](https://github.com/lucidao-developer/altr-lending-smart-contracts/commit/34a671ebe036ab208f49628c2f41fbe967d882ea)).

```diff
 contract Lending {
     uint256 public constant PRECISION = 10000;
-    uint256 public constant MAX_REPAY_GRACE_FEE = 4 * PRECISION;
+    uint256 public constant MAX_REPAY_GRACE_FEE = 400; // FIX: 4% in basis points (PRECISION = 100%)
 ...
     function repay(uint256 totalPayable) external {
         uint256 platformFee;
-        // @> VULN:
+        // fee = repayGraceFee basis points of totalPayable (400 = 4%)
         platformFee += (totalPayable * repayGraceFee) / PRECISION;
```

**Why it stops the exploit.** The harm is the fee: `1000 * 40000 / 10000 = 4000` pulled from a
borrower repaying a 1,000 debt. With the cap at 400 the same line computes
`1000 * 400 / 10000 = 40`. The run's check that the fee recipient received 4,000
(`require(charged == 4_000 ether, "fee")`) reverts with `fee` and the whole run is rolled back.
Repeating the same repayment outside the exploit, the fee recipient gets 40, the lender the
1,000 principal, and the borrower keeps the other 3,960 it was funded with.

**Provenance.** Quantstamp (ALT-1) recommended treating `PRECISION` as 100% and lowering every
fee cap to match. Altr's fix commit did that in `Lending.sol`: `MAX_REPAY_GRACE_FEE = 400`, and
likewise `MAX_PROTOCOL_FEE` 400, `MAX_BASE_ORIGINATION_FEE` 300, `MAX_LIQUIDATION_FEE` 1500 and
`MAX_INTEREST_RATE` 2000, plus removing an extra `/ 100` from the interest and origination-fee
formulas. This PoC's `Lending` models only the grace fee, so the patch takes that one line of
the commit. As in the commit, the `repay` formula itself is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/60243-inconsistent-use-of-basis-points-leading-to-enormous-fees-qu.sol](patch/src/test/60243-inconsistent-use-of-basis-points-leading-to-enormous-fees-qu.sol);
[test/60243-inconsistent-use-of-basis-points-leading-to-enormous-fees-qu_patch.sol](test/60243-inconsistent-use-of-basis-points-leading-to-enormous-fees-qu_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_grace_fee_is_4x` (control, original code) | PASS: fee recipient holds 4,000 on a 1,000 debt, 3,960 more than 4% |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `fee`; the same repayment charges 40, lender gets 1,000, borrower keeps 3,960 |
| `test_patched_graceFeeIsFourPercent` (functionality) | PASS: cap 400 < `PRECISION`; 4% of 2,500 is 100, 4% of 50 is 2, principal paid in full |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same repayment against the fixed `Lending`. "Go to the fix" stops on the fee line, which now
computes 40.
