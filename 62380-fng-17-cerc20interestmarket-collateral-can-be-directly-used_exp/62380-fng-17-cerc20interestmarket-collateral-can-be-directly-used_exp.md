# Fungify interest payment spends cToken collateral and leaves 8.5 DAI of bad debt

> **Vulnerability classes:** vuln/logic/missing-check · vuln/defi/bad-debt

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62380-fng-17-cerc20interestmarket-collateral-can-be-directly-used.md -->
<!-- date: 2023-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 8.5 DAI of bad debt. The borrower keeps 8.5 DAI after `payInterestInternal` removes the 10 ether of cToken collateral that backed it |
| **Vulnerable contract** | `CErc20InterestMarket.payInterestInternal` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Collateral is reduced without `Comptroller.isRedeemAllowed` |

```mermaid
flowchart TD
    A["Borrower posts 10 ether of cToken collateral"] --> B["Borrow 8.5 DAI at the 85 percent factor"]
    B --> C["payInterestInternal converts 10 ether of interest into cTokens"]
    C --> D["VULN accountTokens payer is set to 0 with no health check"]
    D --> E["badDebt is 8.5 DAI and the borrower keeps the DAI"]
    C --> F["Control calls isRedeemAllowed"]
    F --> G["Payment reverts, collateral stays 10 ether, badDebt stays 0"]
```

## TL;DR

`payInterestInternal` is the quoted function. It checks `payInterestAllowed`, converts the interest at the stored exchange rate, and subtracts the cTokens from the payer if the raw balance is large enough. It does not ask whether the payer's remaining collateral still covers their borrow.

The payer has 10 ether of cTokens and has borrowed 8.5 DAI, the maximum the 85 percent factor allows. Paying 10 ether of interest at a 1e18 exchange rate zeros the collateral. `badDebt` becomes 8.5 ether. The DAI has already been sent to the attacker.

The fixed market calls `isRedeemAllowed` first. That returns a non-zero code because zero remaining collateral cannot cover 8.5 DAI, the call reverts, and `badDebt` stays 0.

## The vulnerable code

```solidity
uint256 balancePayer = accountTokens[payer];
require(balancePayer >= interestTokens, "insufficient payer reserve");
accountTokens[payer] = balancePayer - interestTokens; // @> VULN: collateral is reduced with no isRedeemAllowed health check
```

## Impact

The protocol is owed 8.5 DAI and holds none of the payer's collateral against it. The attacker keeps the 8.5 DAI. A redeem of the same 10 ether of cTokens would have been rejected.

## Fix

**Require Comptroller.isRedeemAllowed before interest is paid from cToken collateral.**
`payInterestInternal` now asks the Comptroller whether the payer could redeem `interestTokens`
and requires the answer to be 0 before it reduces `accountTokens[payer]`. Nothing else changes:
no new state, the same external interface, and the rest of the function is as before.

```diff
-    // Quoted from CErc20InterestMarket.payInterestInternal. No redeem check.
+    // Quoted from CErc20InterestMarket.payInterestInternal, with the redeem health check added.
     function payInterestInternal(address borrowMarket, address payer, uint256 interestAmount) internal {
 ...
         uint256 balancePayer = accountTokens[payer];
         require(balancePayer >= interestTokens, "insufficient payer reserve");
-        // Collateral is spent here. redeem's health check is not called.
-        accountTokens[payer] = balancePayer - interestTokens; // @> VULN: collateral is reduced with no isRedeemAllowed health check
+        require(comptroller.isRedeemAllowed(address(this), payer, interestTokens) == 0, "redeem not allowed"); // FIX: same health check as redeem
+        accountTokens[payer] = balancePayer - interestTokens;
```

**Why it stops the exploit.** The attack borrows 8.5 DAI against 10 ether of cTokens and then
pays 10 ether of interest out of that same balance. With the fix, `isRedeemAllowed` sees 0
collateral left against an 8.5 DAI borrow and returns 2, so the payment reverts with
`redeem not allowed`. The revert unwinds the whole `run()`: the collateral stays at 10 ether,
`badDebt` stays 0 and the 8.5 DAI borrow is rolled back with it. A payer whose remaining
collateral still covers the borrow pays interest as before.

**Provenance.** Hexens' recommendation for FNG-17: call `Comptroller.isRedeemAllowed` for the
payer and the payment amount in a `require`, as `redeem` does. The report marks the issue Fixed
but links no fix commit, and Fungify's contracts are not public, so the patch implements the
recommendation. It passes `interestTokens`, the cToken amount being removed, which is what a
redeem checks; at this PoC's 1e18 exchange rate that equals the interest amount.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62380-fng-17-cerc20interestmarket-collateral-can-be-directly-used.sol](patch/src/test/62380-fng-17-cerc20interestmarket-collateral-can-be-directly-used.sol);
[test/62380-fng-17-cerc20interestmarket-collateral-can-be-directly-used_patch.sol](test/62380-fng-17-cerc20interestmarket-collateral-can-be-directly-used_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_interest_payment_creates_bad_debt` (control, original code) | PASS: collateral 10 ether to 0, borrow 8.5 DAI still open, `badDebt` 8.5 ether, borrower keeps 8.5 DAI |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `redeem not allowed`; step by step, collateral stays 10 ether and `badDebt` stays 0 |
| `test_patched_interestPaidFromSurplusCollateral` (functionality) | PASS: 20 ether collateral, 8.5 DAI borrowed, 5 ether of interest paid; 15 ether left, `badDebt` 0 |
| `test_patched_interestPaidWithoutBorrow` (functionality) | PASS: a payer with no borrow pays its whole 10 ether balance |
| `test_patched_paymentThatWouldUndercollateralizeReverts` (boundary) | PASS: paying 11 of 20 ether would leave 7.65 of cover for 8.5 DAI, so it reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed market. "Go to the fix" stops on the `isRedeemAllowed` check that
now reverts the interest payment.
